import CoreGraphics
import Foundation

// Рука: 21 точка (0 — запястье, 4/8/12/16/20 — кончики пальцев) и уверенность в каждой.
// Координаты отражены, как в зеркале: x вправо, y вниз, единица — высота кадра.
struct Hand {
    var points: [CGPoint]
    var sure = [Float](repeating: 1, count: 21)

    // Для новой руки требования строгие, те же, что при обучении.
    var isClear: Bool { sure.min()! > 0.03 && sure.filter { $0 > 0.3 }.count >= 17 }
    // Знакомую руку не теряем, даже если в щипке пальцы закрыли друг друга: хватает ладони.
    var hasPalm: Bool { [0, 5, 9, 13, 17].filter { sure[$0] > 0.3 }.count >= 4 && sure.filter { $0 > 0.3 }.count >= 10 }
}

// Сдвиг рисунка кожи между кадрами: откуда, радиус участка, примерный сдвиг. Единицы те же.
typealias Flow = (_ from: CGPoint, _ radius: Double, _ guess: CGVector) -> CGVector?

enum Swipe: String { case left, right, up, down }
enum ScrollPhase { case began, changed, ended }

// То, что движок жестов умеет делать с компьютером. В проверке подставляется запись в журнал.
protocol Output: AnyObject {
    func move(dx: Double, dy: Double, dragging: Bool)
    func leftDown()
    func leftUp()
    func rightClick()
    func scroll(dx: Double, dy: Double, phase: ScrollPhase)
    func swipe(_ direction: Swipe)
    func zoom(_ zoomIn: Bool)
    func page(forward: Bool)
    func showDesktop()
}

private func dist(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(a.x - b.x, a.y - b.y) }

private func middle(_ h: [CGPoint], _ joints: [Int]) -> CGPoint {
    let n = Double(joints.count)
    return CGPoint(x: joints.reduce(0) { $0 + h[$1].x } / n, y: joints.reduce(0) { $0 + h[$1].y } / n)
}

final class TrackedHand {
    private(set) var points: [CGPoint]
    private(set) var pose = Pose.none
    private(set) var palm: Double // длина ладони, мера всех расстояний
    private(set) var seen: Double
    private(set) var step = CGVector.zero // движение ладони за кадр, в длинах ладони
    private(set) var now: [Float] // вероятности поз в этом кадре
    private var belief: [Float] // они же, сглаженные по времени
    private var pinchFrames = 0
    private var openFrames = 0
    private var calm = CGVector.zero

    static let palmJoints = [0, 5, 9, 13, 17]

    init(_ hand: Hand, model: PoseModel, at t: Double) {
        points = hand.points
        palm = max(dist(points[0], points[9]), 0.01)
        seen = t
        now = [Float](repeating: 0, count: Pose.allCases.count)
        now[0] = 1
        belief = now
        recognize(model)
    }

    func update(_ hand: Hand, model: PoseModel, flow: Flow?, at t: Double) {
        let from = middle(points, Self.palmJoints), to = middle(hand.points, Self.palmJoints)
        let rough = CGVector(dx: to.x - from.x, dy: to.y - from.y)
        // Невидимые точки оставляем там, где они были относительно ладони.
        points = (0..<21).map { hand.sure[$0] > 0.03 ? hand.points[$0] : CGPoint(x: points[$0].x + rough.dx, y: points[$0].y + rough.dy) }
        seen = t
        palm += (max(dist(points[0], points[9]), 0.01) - palm) * 0.1

        // Точный сдвиг берём у рисунка кожи; точки только подсказывают, где искать, и подстраховывают.
        var move = rough
        if let exact = flow?(from, palm * 0.45, rough),
           hypot(exact.dx - rough.dx, exact.dy - rough.dy) < palm * 0.25 { move = exact }
        let raw = CGVector(dx: move.dx / palm, dy: move.dy / palm)
        // Лёгкое сглаживание только на самых малых скоростях: гасит дрожь руки, но не задерживает движение.
        let k = min(1, 0.35 + hypot(raw.dx, raw.dy) * 22)
        calm.dx += (raw.dx - calm.dx) * k
        calm.dy += (raw.dy - calm.dy) * k
        step = calm
        recognize(model)
    }

    private func recognize(_ model: PoseModel) {
        now = model.predict(features(canonical(points)))
        // Щипок узнаём двумя способами: сетью и просто по касанию кончиков.
        let touch = dist(points[4], points[8]) / palm
        let reaches = dist(points[8], points[0]) > dist(points[5], points[0]) * 1.1
        let pinch = Pose.pinch.rawValue
        let isPinch = now[pinch] > 0.5 || (touch < 0.28 && reaches && now[pinch] > 0.1)
        let stillPinch = now[pinch] > 0.35 || (touch < 0.4 && reaches && now[pinch] > 0.05)
        pinchFrames = isPinch ? pinchFrames + 1 : 0
        openFrames = stillPinch ? 0 : openFrames + 1

        for i in belief.indices { belief[i] += (now[i] - belief[i]) * 0.5 }
        // Нажатие — самое важное: на него и на отпускание хватает двух кадров подряд.
        if pose == .pinch ? openFrames < 2 : pinchFrames >= 2 { pose = .pinch; return }
        let best = belief.indices.filter { $0 != pinch }.max { belief[$0] < belief[$1] }!
        // Правый клик срабатывает сразу, поэтому для него уверенность нужна выше.
        if pose == .pinch || belief[best] > (best == Pose.horns.rawValue ? 0.8 : 0.6) { pose = Pose(rawValue: best)! }
    }

    var center: CGPoint { middle(points, Self.palmJoints) }
    var isActive: Bool { ![Pose.none, .palm, .fist].contains(pose) }
    // Кадр не противоречит позе: на переходах между жестами ничего не двигаем.
    var isSteady: Bool { pose == .pinch ? openFrames == 0 : now[pose.rawValue] > 0.25 }
    // Куда смотрит большой палец: -1 вниз, 1 вверх, 0 вбок.
    var thumbDirection: Int {
        let rise = (points[2].y - points[4].y) / palm
        return abs(rise) < 0.3 ? 0 : rise > 0 ? 1 : -1
    }
}

// Рука у края кадра: движение продолжается само, как у тачпада при перетаскивании до края.
struct EdgePush {
    private var travel = (x: 0.0, y: 0.0) // сколько прошли в текущую сторону
    private(set) var direction = CGVector.zero

    mutating func update(_ hand: TrackedHand, step: CGVector, aspect: Double) -> CGVector {
        let c = hand.center, palm = hand.palm
        // Запас до края в длинах ладони: сверху торчат пальцы, снизу запястье.
        direction.dx = push(&travel.x, step.dx, before: c.x / palm - 1.4, after: (aspect - c.x) / palm - 1.4)
        direction.dy = push(&travel.y, step.dy, before: c.y / palm - 1.9, after: (1 - c.y) / palm - 1.3)
        let speed = 1.6 / 30 // ладоней за кадр
        return CGVector(dx: direction.dx * speed, dy: direction.dy * speed)
    }

    private func push(_ travel: inout Double, _ step: Double, before: Double, after: Double) -> Double {
        // Разворот обнуляет путь: чуть вернули руку — само собой уже не едет.
        if step * travel < 0, abs(step) > 0.012 { travel = 0 }
        travel += step
        if travel < -0.3, before < 0.4 { return -min(1, (0.4 - before) / 0.8) }
        if travel > 0.3, after < 0.4 { return min(1, (0.4 - after) / 0.8) }
        return 0
    }
}

final class GestureEngine {
    var speed = 1.0
    var screenWidth = 1500.0
    private(set) var hands: [TrackedHand] = []
    private(set) var primary: TrackedHand?
    private(set) var isZooming = false
    private(set) var isPushing = false
    // Что показать на экране с полоской заполнения: символ и доля пути.
    private(set) var progress: (symbol: String, part: Double)?

    var model: PoseModel
    private unowned let output: Output
    private var lastPose = Pose.none
    private var edge = EdgePush()
    private var lastFrame = 0.0
    private var pace = 0.0 // сглаженная скорость руки, ладоней в секунду

    // Щипок решает, чем стать, по ходу дела: отпустили — клик, повели — перетаскивание, подержали — правый клик.
    private enum Pinch { case none, waiting(since: Double), dragging, spent }
    private var pinch = Pinch.none
    private var pinchTravel = CGVector.zero

    private var scrolling = false
    private var swipeTravel = CGVector.zero
    private var swipeCount = 0
    private var swipeBlockedUntil = 0.0
    private var zoomBase = 0.0
    private var holdSince = 0.0 // для жестов, которые надо подержать
    private var holdDone = false

    static let longPress = 0.8
    static let hold = 0.5

    init(model: PoseModel, output: Output) {
        self.model = model
        self.output = output
    }

    // Отпускает всё, что было нажато: рука пропала или управление выключили.
    func reset() {
        if case .waiting = pinch { pinch = .spent }
        endPose()
        isZooming = false
        hands = []
        primary = nil
        lastPose = .none
    }

    func process(_ detected: [Hand], aspect: Double, flow: Flow? = nil, at t: Double) {
        track(detected, flow: flow, at: t)
        guard let hand = primary else {
            if lastPose != .none { endPose(); lastPose = .none }
            isZooming = false
            return
        }
        if handleZoom() { return }
        if hand.pose != lastPose {
            endPose()
            lastPose = hand.pose
            beginPose(hand, at: t)
        }
        guard hand.seen == t, hand.isSteady else { return }
        continuePose(hand, aspect: aspect, at: t)
    }

    private func track(_ detected: [Hand], flow: Flow?, at t: Double) {
        var free = hands
        defer { lastFrame = t }
        for hand in detected {
            let wrist = hand.points[0]
            let near = free.indices.min { dist(free[$0].points[0], wrist) < dist(free[$1].points[0], wrist) }
            if let i = near, dist(free[i].points[0], wrist) < 0.35, hand.hasPalm {
                let known = free.remove(at: i)
                // Рисунок кожи сравниваем только с прошлым кадром: если руку пропустили, он уже не о том.
                known.update(hand, model: model, flow: known.seen == lastFrame ? flow : nil, at: t)
            } else if hand.isClear {
                hands.append(TrackedHand(hand, model: model, at: t))
            }
        }
        hands.removeAll { t - $0.seen > 0.3 }
        if let p = primary, !hands.contains(where: { $0 === p }) { primary = nil }
        // Главная — та рука, что показывает жест; лежащая на столе не мешает.
        if primary == nil || !primary!.isActive {
            primary = hands.first { $0.isActive } ?? primary ?? hands.max { $0.palm < $1.palm }
        }
    }

    private func handleZoom() -> Bool {
        let pinching = hands.filter { $0.pose == .pinch }
        if case .dragging = pinch { return false }
        guard pinching.count == 2 else {
            if isZooming {
                // Пока обе руки не разжаты, щипок оставшейся не должен превратиться в клик.
                if !pinching.isEmpty { return true }
                isZooming = false
                lastPose = .none
            }
            return false
        }
        let span = dist(pinching[0].center, pinching[1].center)
        if !isZooming {
            pinch = .spent
            endPose()
            isZooming = true
            zoomBase = span
        }
        if span > zoomBase * 1.15 { output.zoom(true); zoomBase = span }
        if span < zoomBase / 1.15 { output.zoom(false); zoomBase = span }
        return true
    }

    private func beginPose(_ hand: TrackedHand, at t: Double) {
        edge = EdgePush()
        holdSince = t
        holdDone = false
        switch hand.pose {
        case .point: pace = 0
        case .pinch:
            pinchTravel = .zero
            pinch = .waiting(since: t)
        case .horns: output.rightClick()
        case .three:
            swipeTravel = .zero
            swipeCount = 0
        default: break
        }
    }

    private func continuePose(_ hand: TrackedHand, aspect: Double, at t: Double) {
        switch hand.pose {
        case .point:
            // Пальцы сходятся к щипку: притормаживаем, чтобы не съехать с кнопки.
            let closing = min(1, max(0, (dist(hand.points[4], hand.points[8]) / hand.palm - 0.3) / 0.25))
            move(withEdge(hand, aspect), factor: closing, dragging: false)
        case .pinch: pinch(hand, aspect: aspect, at: t)
        case .two:
            // Прокрутка либо вдоль, либо поперёк: случайный уход вбок не мешает.
            let step = withEdge(hand, aspect), vertical = abs(step.dy) >= abs(step.dx)
            let k = 1000 * speed
            output.scroll(dx: vertical ? 0 : step.dx * k, dy: vertical ? step.dy * k : 0,
                          phase: scrolling ? .changed : .began)
            scrolling = true
        case .three: swipe(hand, at: t)
        case .thumb:
            let direction = hand.thumbDirection
            guard direction != 0 else { holdSince = t; progress = nil; return }
            hold("chevron.\(direction > 0 ? "right" : "left")", at: t) { output.page(forward: direction > 0) }
        case .call: hold("menubar.dock.rectangle", at: t) { output.showDesktop() }
        default: break
        }
    }

    private func pinch(_ hand: TrackedHand, aspect: Double, at t: Double) {
        switch pinch {
        case .waiting(let since):
            pinchTravel.dx += hand.step.dx
            pinchTravel.dy += hand.step.dy
            if hypot(pinchTravel.dx, pinchTravel.dy) > 0.18 {
                progress = nil
                output.leftDown()
                pinch = .dragging
                edge = EdgePush()
                // Догоняем путь, пройденный, пока решали, что это перетаскивание.
                move(pinchTravel, factor: 1, dragging: true)
                return
            }
            let part = (t - since) / Self.longPress
            progress = part > 0.35 ? ("contextualmenu.and.cursorarrow", min(part, 1)) : nil
            if part >= 1 {
                output.rightClick()
                pinch = .spent
            }
        case .dragging: move(withEdge(hand, aspect), factor: 1, dragging: true)
        case .none, .spent: break
        }
    }

    private func hold(_ symbol: String, at t: Double, _ action: () -> Void) {
        guard !holdDone else { return }
        let part = (t - holdSince) / Self.hold
        progress = part > 0.2 ? (symbol, min(part, 1)) : nil
        if part >= 1 { action(); holdDone = true }
    }

    private func withEdge(_ hand: TrackedHand, _ aspect: Double) -> CGVector {
        let push = edge.update(hand, step: hand.step, aspect: aspect)
        isPushing = push != .zero
        return CGVector(dx: hand.step.dx + push.dx, dy: hand.step.dy + push.dy)
    }

    private func swipe(_ hand: TrackedHand, at t: Double) {
        guard t > swipeBlockedUntil else { swipeTravel = .zero; return }
        swipeTravel.dx += hand.step.dx
        swipeTravel.dy += hand.step.dy
        let (x, y) = (swipeTravel.dx, swipeTravel.dy)
        let direction: Swipe = abs(x) > abs(y) ? (x < 0 ? .left : .right) : (y < 0 ? .up : .down)
        // Следующий стол подряд просит чуть больший путь, чтобы не проскочить лишний.
        let part = max(abs(x), abs(y)) / (swipeCount == 0 ? 0.5 : 0.9)
        progress = part > 0.15 ? ("arrow.\(direction.rawValue)", min(part, 1)) : nil
        guard part >= 1 else { return }
        output.swipe(direction)
        swipeCount += 1
        swipeTravel = .zero
        swipeBlockedUntil = t + 0.45
    }

    private func endPose() {
        switch pinch {
        case .waiting: output.leftDown(); output.leftUp()
        case .dragging: output.leftUp()
        case .none, .spent: break
        }
        pinch = .none
        if scrolling { output.scroll(dx: 0, dy: 0, phase: .ended) }
        scrolling = false
        isPushing = false
        progress = nil
    }

    // Разгон как у тачпада: медленно — точно, быстро — далеко.
    private func move(_ step: CGVector, factor: Double, dragging: Bool) {
        pace += (hypot(step.dx, step.dy) * 30 - pace) * 0.5
        let curve = 0.35 + 0.65 * min(pace, 1) + 0.3 * min(max(pace - 1, 0), 3)
        let gain = screenWidth * 0.3 * speed * factor * curve
        output.move(dx: step.dx * gain, dy: step.dy * gain, dragging: dragging)
    }
}
