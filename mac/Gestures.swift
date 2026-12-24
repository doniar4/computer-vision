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
enum Command: String { case back, forward, desktop, nextTab, previousTab, apps, minimize, louder, quieter, playPause }

// То, что движок жестов умеет делать с компьютером. В проверке подставляется запись в журнал.
protocol Output: AnyObject {
    func move(dx: Double, dy: Double, dragging: Bool)
    func leftDown()
    func leftUp()
    func rightClick()
    func scroll(dx: Double, dy: Double, phase: ScrollPhase)
    func swipe(_ direction: Swipe)
    func zoom(_ zoomIn: Bool)
    func run(_ command: Command)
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
    private var otherPose = 0 // сколько кадров ещё помним, что недавно был кулак, ладонь или несколько пальцев
    private var openFrames = 0
    private var calm = CGVector.zero
    private var drift = CGVector.zero // средняя скорость за последние кадры
    private var usualTouch = 0.0 // обычное расстояние между кончиками, пока рука ведёт курсор
    var isGripping = false // рука что-то тащит: щипок держим цепко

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
        // Дрожь ходит туда-сюда и в среднем стоит на месте, настоящее движение идёт в одну сторону.
        // Поэтому сглаживаем по средней скорости: дрожь гаснет, а движение не задерживается.
        drift.dx += (raw.dx - drift.dx) * 0.3
        drift.dy += (raw.dy - drift.dy) * 0.3
        let k = min(1, 0.25 + max(0, hypot(drift.dx, drift.dy) - 0.002) * 40)
        calm.dx += (raw.dx - calm.dx) * k
        calm.dy += (raw.dy - calm.dy) * k
        step = calm
        recognize(model)
    }

    private func recognize(_ model: PoseModel) {
        let shape = canonical(points)
        now = model.predict(features(shape))
        // Вероятность ладони делим между открытой ладонью и четырьмя пальцами.
        let palm = Pose.palm.rawValue, folded = foldedThumb(shape)
        now.append(now[palm] * folded)
        now[palm] *= 1 - folded
        // Щипок узнаём двумя способами: сетью и просто по касанию кончиков.
        let touch = touch, reaches = reach > 1.1
        let pinch = Pose.pinch.rawValue
        let isPinch = now[pinch] > 0.5 || (touch < 0.28 && reaches && now[pinch] > 0.1)
        let stillPinch = now[pinch] > 0.35 || (touch < 0.4 && reaches && now[pinch] > 0.05)
        pinchFrames = isPinch ? pinchFrames + 1 : 0
        openFrames = stillPinch ? 0 : openFrames + 1

        for i in belief.indices { belief[i] += (now[i] - belief[i]) * 0.5 }
        // Пальцы разошлись — запоминаем сразу, сходятся — почти не меняем: это может быть начало щипка.
        if pose == .point { usualTouch += (touch - usualTouch) * (touch > usualTouch ? 0.4 : 0.05) } else { usualTouch = 0 }
        // Нажатие — самое важное: на него и на отпускание хватает двух кадров подряд.
        // Но кулак или ладонь на ходу бывают похожи на щипок, поэтому после них ждём дольше.
        let afterOther = otherPose > 0
        otherPose = [.palm, .four, .fist, .two, .three].contains(pose) ? 5 : otherPose - 1
        if pose == .pinch ? openFrames < (isGripping ? 4 : 2) : pinchFrames >= (afterOther ? 4 : 2) { pose = .pinch; return }
        // «Ничего» побеждает только с запасом: лучше узнать не самый чёткий жест, чем не послушаться.
        func weight(_ i: Int) -> Float { i == Pose.none.rawValue ? belief[i] * 0.5 : belief[i] }
        let best = belief.indices.filter { $0 != pinch }.max { weight($0) < weight($1) }!
        // Правый клик срабатывает сразу, поэтому для него уверенность нужна выше.
        if pose == .pinch || belief[best] > (best == Pose.horns.rawValue ? 0.8 : best == Pose.point.rawValue ? 0.4 : 0.5) { pose = Pose(rawValue: best)! }
    }

    // Расстояние между кончиками большого и указательного, в длинах ладони.
    var touch: Double { dist(points[4], points[8]) / palm }
    // Насколько кончик указательного дальше от запястья, чем его костяшка.
    var reach: Double { dist(points[8], points[0]) / max(dist(points[5], points[0]), 0.001) }
    // 1 — курсор идёт свободно, 0 — пальцы почти сошлись к щипку и он стоит.
    // Сравниваем с обычным положением: у пальца, направленного на экран, кончики на картинке и так рядом.
    var freedom: Double {
        guard usualTouch > 0.55 else { return 1 }
        return min(1, max(0, (touch / usualTouch - 0.35) / 0.3))
    }
    var center: CGPoint { middle(points, Self.palmJoints) }
    var isActive: Bool { ![Pose.none, .palm, .fist].contains(pose) }
    // Кадр не противоречит позе: на переходах между жестами ничего не двигаем.
    var isSteady: Bool { pose == .pinch ? openFrames == 0 : now[pose.rawValue] > 0.25 }
    // Пальцы смотрят вверх.
    var isUpright: Bool { points[0].y - points[12].y > palm }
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
    private(set) var progress: (symbol: String, part: Double?)?

    // Щипок пойман и ещё не решено, что это: доля пути до правого клика.
    private(set) var pinchPart: Double?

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
    private var pinchEnded = -1.0

    private var scrolling = false
    private var vertical = true
    private var scrollTrend = CGVector.zero
    private var swipeTravel = CGVector.zero
    private var swipeCount = 0
    private var stillFrames = 0 // сколько кадров четыре пальца стояли перед взмахом
    private var fourSince = 0.0 // когда показали четыре пальца или последний раз ими махнули
    private var lastSwipe: (direction: Swipe, t: Double)?
    private var swipeBlockedUntil = 0.0
    private var zoomBase = 0.0
    private var holdSince = 0.0 // для жестов, которые надо подержать
    private var holdDone = false
    private var volumeTravel = 0.0
    private var palmsSince: Double? // обе ладони подняты
    private var palmsDone = false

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
        if handleZoom() || handlePalms(at: t) { return }
        if hand.pose != lastPose {
            // Пальцы сжимались в кулак и по дороге сошлись: это не клик.
            if case .waiting(let since) = pinch, hand.pose == .fist, t - since < 0.1 { pinch = .spent }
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

    // Две ладони разом: «стоп», пауза или продолжение музыки и видео.
    private func handlePalms(at t: Double) -> Bool {
        let palms = hands.filter { [.palm, .four].contains($0.pose) && $0.seen == t && $0.isUpright }
        guard palms.count == 2 else {
            if palmsSince != nil { progress = nil }
            palmsSince = nil
            palmsDone = false
            return false
        }
        if palmsSince == nil {
            endPose()
            lastPose = .palm
            palmsSince = t
        }
        let part = (t - palmsSince!) / 1.0
        progress = !palmsDone && part > 0.2 ? ("playpause.fill", min(part, 1)) : nil
        if part >= 1, !palmsDone { output.run(.playPause); palmsDone = true }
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
        // Разжимающийся щипок на миг похож на «рожки»: сразу после него правый клик не делаем.
        case .horns: if t - pinchEnded > 0.4 { output.rightClick() }
        case .two:
            vertical = true
            scrollTrend = .zero
        case .call: volumeTravel = 0
        case .three, .four:
            swipeTravel = .zero
            swipeCount = 0
            lastSwipe = nil
            stillFrames = 0
            fourSince = lastFrame
        default: break
        }
    }

    private func continuePose(_ hand: TrackedHand, aspect: Double, at t: Double) {
        switch hand.pose {
        case .point:
            // Пальцы сходятся к щипку: притормаживаем, чтобы не съехать с кнопки.
            move(withEdge(hand, aspect), factor: hand.freedom, dragging: false)
        case .pinch: pinch(hand, aspect: aspect, at: t)
        case .two:
            // Прокрутка либо вдоль, либо поперёк. Направление держим, пока рука явно не пошла в другую сторону.
            let step = withEdge(hand, aspect)
            scrollTrend.dx = scrollTrend.dx * 0.85 + abs(step.dx)
            scrollTrend.dy = scrollTrend.dy * 0.85 + abs(step.dy)
            if vertical ? scrollTrend.dx > scrollTrend.dy * 2 : scrollTrend.dy > scrollTrend.dx * 1.2 { vertical.toggle() }
            let k = 1000 * speed
            output.scroll(dx: vertical ? 0 : step.dx * k, dy: vertical ? step.dy * k : 0,
                          phase: scrolling ? .changed : .began)
            scrolling = true
        case .three: swipe(hand, at: t) { output.swipe($0) }
        case .four:
            swipe(hand, at: t) {
                switch $0 {
                case .left: output.run(.nextTab)
                case .right: output.run(.previousTab)
                case .up: output.run(.apps)
                case .down: output.run(.minimize)
                }
            }
        case .thumb:
            let direction = hand.thumbDirection
            guard direction != 0 else { holdSince = t; progress = nil; return }
            hold("chevron.\(direction > 0 ? "right" : "left")", at: t) { output.run(direction > 0 ? .forward : .back) }
        case .call:
            // Повели вверх или вниз — громкость, замерли — рабочий стол.
            volumeTravel += hand.step.dy
            let turning = progress?.symbol == "speaker.wave.2.fill"
            if !holdDone || turning, abs(volumeTravel) > (turning ? 0.1 : 0.2) {
                output.run(volumeTravel < 0 ? .louder : .quieter)
                volumeTravel = 0
                holdDone = true
                progress = ("speaker.wave.2.fill", nil)
            } else if !turning {
                hold("menubar.dock.rectangle", at: t) { output.run(.desktop) }
            }
        default: break
        }
    }

    private func pinch(_ hand: TrackedHand, aspect: Double, at t: Double) {
        switch pinch {
        case .waiting(let since):
            pinchTravel.dx += hand.step.dx
            pinchTravel.dy += hand.step.dy
            if hypot(pinchTravel.dx, pinchTravel.dy) > 0.18 {
                pinchPart = nil
                output.leftDown()
                pinch = .dragging
                hand.isGripping = true
                edge = EdgePush()
                // Догоняем путь, пройденный, пока решали, что это перетаскивание.
                move(pinchTravel, factor: 1, dragging: true)
                return
            }
            let part = (t - since) / Self.longPress
            // Первую треть кольцо стоит пустым: обычный клик не должен выглядеть как начало правого.
            pinchPart = min(max(0, (part - 0.35) / 0.65), 1)
            if part >= 1 {
                output.rightClick()
                pinchPart = nil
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

    private func swipe(_ hand: TrackedHand, at t: Double, _ action: (Swipe) -> Void) {
        guard t > swipeBlockedUntil else { swipeTravel = .zero; return }
        // Расслабленная ладонь похожа на четыре пальца. Но её либо сразу уводят, либо долго держат на месте,
        // а перед взмахом рука замирает лишь на миг.
        if hand.pose == .four, stillFrames < 2 || (swipeTravel == .zero || progress == nil) && t - fourSince > 1.5 {
            stillFrames = hypot(hand.step.dx, hand.step.dy) < 0.04 ? stillFrames + 1 : 0
            swipeTravel = .zero
            return
        }
        // Медленный снос не копится: свайп — это взмах.
        swipeTravel.dx = swipeTravel.dx * (hand.pose == .four ? 0.95 : 0.985) + hand.step.dx
        swipeTravel.dy = swipeTravel.dy * (hand.pose == .four ? 0.95 : 0.985) + hand.step.dy
        // После взмаха рука возвращается на место. Это не команда листать назад.
        if let last = lastSwipe, t - last.t < 1.5 {
            switch last.direction {
            case .left: swipeTravel.dx = min(swipeTravel.dx, 0)
            case .right: swipeTravel.dx = max(swipeTravel.dx, 0)
            case .up: swipeTravel.dy = min(swipeTravel.dy, 0)
            case .down: swipeTravel.dy = max(swipeTravel.dy, 0)
            }
        }
        let (x, y) = (swipeTravel.dx, swipeTravel.dy)
        let direction: Swipe = abs(x) > abs(y) ? (x < 0 ? .left : .right) : (y < 0 ? .up : .down)
        // Следующий стол или вкладка подряд просит чуть больший путь, чтобы не проскочить лишнее.
        let part = max(abs(x), abs(y)) / (swipeCount == 0 ? 0.5 : hand.pose == .four ? 0.6 : 0.9)
        progress = part > 0.15 ? ("arrow.\(direction.rawValue)", min(part, 1)) : nil
        guard part >= 1 else { return }
        action(direction)
        lastSwipe = (direction, t)
        fourSince = t
        swipeCount += 1
        swipeTravel = .zero
        swipeBlockedUntil = t + 0.45
    }

    private func endPose() {
        if case .none = pinch {} else { pinchEnded = lastFrame }
        switch pinch {
        case .waiting: output.leftDown(); output.leftUp()
        case .dragging: output.leftUp()
        case .none, .spent: break
        }
        pinch = .none
        hands.forEach { $0.isGripping = false }
        if scrolling { output.scroll(dx: 0, dy: 0, phase: .ended) }
        scrolling = false
        isPushing = false
        progress = nil
        pinchPart = nil
    }

    // Разгон как у тачпада: медленно — точно, быстро — далеко.
    private func move(_ step: CGVector, factor: Double, dragging: Bool) {
        pace += (hypot(step.dx, step.dy) * 30 - pace) * 0.5
        let curve = 0.35 + 0.65 * min(pace, 1) + 0.3 * min(max(pace - 1, 0), 3)
        let gain = screenWidth * 0.3 * speed * factor * curve
        output.move(dx: step.dx * gain, dy: step.dy * gain, dragging: dragging)
    }
}
