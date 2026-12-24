import CoreGraphics
import Foundation

// Рука: 21 точка (0 — запястье, 4/8/12/16/20 — кончики пальцев).
// Координаты отражены, как в зеркале: x вправо, y вниз, единица — высота кадра.
typealias Hand = [CGPoint]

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
}

private func dist(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(a.x - b.x, a.y - b.y) }

private func middle(_ h: Hand, _ joints: [Int]) -> CGPoint {
    let n = Double(joints.count)
    return CGPoint(x: joints.reduce(0) { $0 + h[$1].x } / n, y: joints.reduce(0) { $0 + h[$1].y } / n)
}

// Фильтр One Euro: медленное движение сглаживает сильно, быстрое почти не задерживает.
struct Smoother {
    private var value: CGPoint?
    private var speed = 0.0
    private var time = 0.0

    // Возвращает сдвиг сглаженной точки с прошлого кадра.
    mutating func add(_ p: CGPoint, at t: Double, scale: Double) -> CGVector {
        guard let old = value, t > time else { value = p; time = t; return .zero }
        let dt = t - time
        func alpha(_ cutoff: Double) -> Double { let r = 2 * .pi * cutoff * dt; return r / (r + 1) }
        speed += (dist(p, old) / scale / dt - speed) * alpha(1)
        let a = alpha(1 + 2.5 * speed)
        let new = CGPoint(x: old.x + (p.x - old.x) * a, y: old.y + (p.y - old.y) * a)
        value = new
        time = t
        return CGVector(dx: new.x - old.x, dy: new.y - old.y)
    }
}

final class TrackedHand {
    private(set) var points: Hand
    private(set) var pose = Pose.none
    private(set) var palm: Double // длина ладони, мера всех расстояний
    private(set) var seen: Double
    private(set) var knuckleStep = CGVector.zero // движение ладони, в длинах ладони
    private(set) var now: [Float] // вероятности поз в этом кадре
    private var belief: [Float] // они же, сглаженные по времени
    private var knuckles = Smoother()

    init(_ points: Hand, model: PoseModel, at t: Double) {
        self.points = points
        palm = max(dist(points[0], points[9]), 0.01)
        seen = t
        now = [Float](repeating: 0, count: Pose.allCases.count)
        now[0] = 1
        belief = now
        update(points, model: model, at: t)
    }

    func update(_ new: Hand, model: PoseModel, at t: Double) {
        points = new
        seen = t
        palm += (max(dist(new[0], new[9]), 0.01) - palm) * 0.1
        // Всё ведёт середина костяшек: четыре точки дрожат меньше одной и стоят на месте,
        // когда пальцы сгибаются, распрямляются или сходятся в щипок.
        knuckleStep = scaled(knuckles.add(middle(new, [5, 9, 13, 17]), at: t, scale: palm))

        now = model.predict(features(canonical(new)))
        for i in belief.indices { belief[i] += (now[i] - belief[i]) * 0.5 }
        // Правый клик срабатывает сразу, поэтому для него уверенность нужна выше.
        if let best = belief.indices.max(by: { belief[$0] < belief[$1] }), let candidate = Pose(rawValue: best),
           candidate != pose, belief[best] > (candidate == .horns ? 0.8 : 0.6) {
            pose = candidate
        }
    }

    private func scaled(_ v: CGVector) -> CGVector { CGVector(dx: v.dx / palm, dy: v.dy / palm) }

    var center: CGPoint { middle(points, [5, 9, 13, 17]) }
    var isActive: Bool { ![Pose.none, .palm, .fist].contains(pose) }
    // Кадр не противоречит позе: на переходах между жестами ничего не двигаем.
    var isSteady: Bool { now[pose.rawValue] > 0.25 }
}

// Рука у края кадра: движение продолжается само, как у тачпада при перетаскивании до края.
struct EdgePush {
    private var travel = (x: 0.0, y: 0.0) // сколько прошли в текущую сторону
    private(set) var direction = CGVector.zero

    mutating func update(_ hand: TrackedHand, step: CGVector, aspect: Double) -> CGVector {
        let c = hand.center, palm = hand.palm
        // Запас до края в длинах ладони: сверху торчат пальцы, снизу запястье.
        direction.dx = push(&travel.x, step.dx, before: c.x / palm - 1.4, after: (aspect - c.x) / palm - 1.4)
        direction.dy = push(&travel.y, step.dy, before: c.y / palm - 1.7, after: (1 - c.y) / palm - 1.5)
        let speed = 2.2 / 30 // ладоней за кадр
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
    // Направление и доля пути до переключения стола: для символа на экране.
    private(set) var swipeProgress: (direction: Swipe, part: Double)?

    private let model: PoseModel
    private unowned let output: Output
    private var lastPose = Pose.none
    private var pressed = false
    private var pressPendingSince: Double?
    private var pinchTravel = CGVector.zero
    private var dragging = false
    private var scrolling = false
    private var swipeTravel = CGVector.zero
    private var swipeCount = 0
    private var swipeBlockedUntil = 0.0
    private var zoomBase = 0.0
    private var pace = 0.0 // сглаженная скорость руки, ладоней в секунду
    private var edge = EdgePush()

    init(model: PoseModel, output: Output) {
        self.model = model
        self.output = output
    }

    // Отпускает всё, что было нажато: рука пропала или управление выключили.
    func reset() {
        pressPendingSince = nil
        endPose()
        isZooming = false
        hands = []
        primary = nil
        lastPose = .none
    }

    func process(_ detected: [Hand], aspect: Double, at t: Double) {
        track(detected, at: t)
        guard let hand = primary else {
            if lastPose != .none { endPose(); lastPose = .none }
            isZooming = false
            return
        }
        if handleZoom(at: t) { return }
        if hand.pose != lastPose {
            endPose()
            lastPose = hand.pose
            beginPose(hand, at: t)
        }
        guard hand.seen == t, hand.isSteady else { return }
        continuePose(hand, aspect: aspect, at: t)
    }

    private func track(_ detected: [Hand], at t: Double) {
        var free = hands
        for points in detected {
            let near = free.indices.min { dist(free[$0].points[0], points[0]) < dist(free[$1].points[0], points[0]) }
            if let i = near, dist(free[i].points[0], points[0]) < 0.35 {
                free.remove(at: i).update(points, model: model, at: t)
            } else {
                hands.append(TrackedHand(points, model: model, at: t))
            }
        }
        hands.removeAll { t - $0.seen > 0.3 }
        if let p = primary, !hands.contains(where: { $0 === p }) { primary = nil }
        // Главная — та рука, что показывает жест; лежащая на столе не мешает.
        if primary == nil || !primary!.isActive {
            primary = hands.first { $0.isActive } ?? primary ?? hands.max { $0.palm < $1.palm }
        }
    }

    private func handleZoom(at t: Double) -> Bool {
        let pinching = hands.filter { $0.pose == .pinch }
        guard pinching.count == 2, !dragging else {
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
            pressPendingSince = nil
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
        switch hand.pose {
        case .point: pace = 0
        case .pinch:
            pinchTravel = .zero
            // Вторая рука тоже что-то показывает: чуть ждём, вдруг это масштаб двумя руками.
            if hands.contains(where: { $0 !== hand && $0.isActive }) { pressPendingSince = t } else { press() }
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
            let step = withEdge(hand, hand.knuckleStep, aspect)
            move(step, factor: max(0, 1 - 1.6 * Double(hand.now[Pose.pinch.rawValue])), dragging: false)
        case .pinch:
            if let since = pressPendingSince, t - since > 0.2 { pressPendingSince = nil; press() }
            guard pressed else { return }
            if !dragging {
                pinchTravel.dx += hand.knuckleStep.dx
                pinchTravel.dy += hand.knuckleStep.dy
                dragging = hypot(pinchTravel.dx, pinchTravel.dy) > 0.18
                if dragging { edge = EdgePush() }
            }
            if dragging { move(withEdge(hand, hand.knuckleStep, aspect), factor: 1, dragging: true) }
        case .two:
            // Прокрутка либо вдоль, либо поперёк: случайный уход вбок не мешает.
            let step = withEdge(hand, hand.knuckleStep, aspect), vertical = abs(step.dy) >= abs(step.dx)
            let k = 750 * speed
            output.scroll(dx: vertical ? 0 : step.dx * k, dy: vertical ? step.dy * k : 0,
                          phase: scrolling ? .changed : .began)
            scrolling = true
        case .three: swipe(hand, at: t)
        default: break
        }
    }

    private func withEdge(_ hand: TrackedHand, _ step: CGVector, _ aspect: Double) -> CGVector {
        let push = edge.update(hand, step: step, aspect: aspect)
        isPushing = push != .zero
        return CGVector(dx: step.dx + push.dx, dy: step.dy + push.dy)
    }

    private func swipe(_ hand: TrackedHand, at t: Double) {
        guard t > swipeBlockedUntil else { swipeTravel = .zero; return }
        swipeTravel.dx += hand.knuckleStep.dx
        swipeTravel.dy += hand.knuckleStep.dy
        let (x, y) = (swipeTravel.dx, swipeTravel.dy)
        let direction: Swipe = abs(x) > abs(y) ? (x < 0 ? .left : .right) : (y < 0 ? .up : .down)
        // Следующий стол подряд просит чуть больший путь, чтобы не проскочить лишний.
        let part = max(abs(x), abs(y)) / (swipeCount == 0 ? 0.5 : 0.9)
        swipeProgress = part > 0.15 ? (direction, min(part, 1)) : nil
        guard part >= 1 else { return }
        output.swipe(direction)
        swipeCount += 1
        swipeTravel = .zero
        swipeBlockedUntil = t + 0.45
    }

    private func endPose() {
        if pressPendingSince != nil { press() }
        pressPendingSince = nil
        if pressed { output.leftUp() }
        pressed = false
        dragging = false
        if scrolling { output.scroll(dx: 0, dy: 0, phase: .ended) }
        scrolling = false
        isPushing = false
        swipeProgress = nil
    }

    private func press() {
        output.leftDown()
        pressed = true
    }

    // Как у тачпада: медленно — точно, быстро — далеко. Весь экран — около четырёх ладоней.
    private func move(_ step: CGVector, factor: Double, dragging: Bool) {
        pace += (hypot(step.dx, step.dy) * 30 - pace) * 0.35
        // Почти неподвижная рука курсор не двигает: это дрожь, а не движение.
        let ramp = min(1, max(0, (pace - 0.06) / 0.2))
        let gain = screenWidth / 4 * speed * factor * ramp * min(1.7, 0.55 + pace * 0.25)
        output.move(dx: step.dx * gain, dy: step.dy * gain, dragging: dragging)
    }
}
