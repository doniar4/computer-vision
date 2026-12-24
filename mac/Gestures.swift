import CoreGraphics
import Foundation

// Рука: 21 точка в том же порядке, что у MediaPipe (0 — запястье, 4/8/12/16/20 — кончики).
// Координаты уже отражены, как в зеркале: x вправо, y вниз, единица — высота кадра.
typealias Hand = [CGPoint]

enum Pose: String {
    case none = "—"
    case point = "Указательный: курсор"
    case pinch = "Щипок: нажатие"
    case rightPinch = "Щипок средним: правый клик"
    case two = "Два пальца: прокрутка"
    case three = "Три пальца: смахивание"
    case palm = "Ладонь: пауза"
    case fist = "Кулак: пауза"
}

enum Swipe: String { case left, right, up, down }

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

enum ScrollPhase { case began, changed, ended }

private func dist(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(a.x - b.x, a.y - b.y) }

func palmSize(_ h: Hand) -> Double { max(dist(h[0], h[9]), 0.01) }

// previous нужен, чтобы щипок не дрожал: начинается на 0.25 длины ладони, кончается на 0.42.
func classify(_ h: Hand, previous: Pose) -> Pose {
    let palm = palmSize(h)
    func reaches(_ tip: Int, _ base: Int) -> Bool { dist(h[tip], h[0]) > dist(h[base], h[0]) * 1.1 }
    let indexGap = dist(h[4], h[8]) / palm
    let middleGap = dist(h[4], h[12]) / palm

    // Прижатый к ладони палец щипком не считается: в кулаке большой всегда рядом с остальными.
    if reaches(8, 5), indexGap < (previous == .pinch ? 0.42 : 0.25), previous != .rightPinch,
       previous == .pinch || indexGap <= middleGap {
        return .pinch
    }
    if reaches(12, 9), middleGap < (previous == .rightPinch ? 0.42 : 0.25), previous != .pinch {
        return .rightPinch
    }

    let straight = [5, 9, 13, 17].map { dist(h[$0 + 3], h[0]) > dist(h[$0 + 1], h[0]) * 1.05 }
    switch (straight[0], straight[1], straight[2], straight[3]) {
    case (true, false, false, false): return .point
    case (true, true, false, false): return .two
    case (true, true, true, false): return .three
    case (true, true, true, true): return .palm
    case (false, false, false, false): return .fist
    default: return .none
    }
}

// Фильтр One Euro: медленное движение сглаживает сильно, быстрое почти не задерживает.
struct Smoother {
    private var value: CGPoint?
    private var speed = 0.0
    private var time = 0.0

    mutating func add(_ p: CGPoint, at t: Double, scale: Double) -> CGPoint {
        guard let old = value, t > time else { value = p; time = t; return p }
        let dt = t - time
        func alpha(_ cutoff: Double) -> Double { let r = 2 * .pi * cutoff * dt; return r / (r + 1) }
        speed += (dist(p, old) / scale / dt - speed) * alpha(1)
        let a = alpha(1.2 + 1.5 * speed)
        let new = CGPoint(x: old.x + (p.x - old.x) * a, y: old.y + (p.y - old.y) * a)
        value = new
        time = t
        return new
    }
}

final class TrackedHand {
    var points: Hand
    var pose = Pose.none
    var raw = Pose.none
    var frames = 0
    var seen: Double
    var palm: Double
    var smoother = Smoother()
    var anchor: CGPoint
    var step = CGVector.zero

    init(_ points: Hand, at t: Double) {
        self.points = points
        seen = t
        palm = palmSize(points)
        anchor = points[5]
    }

    func update(_ new: Hand, at t: Double) {
        points = new
        palm += (palmSize(new) - palm) * 0.1
        // Ведём по основанию указательного: когда пальцы сжимаются в щипок, оно почти не двигается.
        let next = smoother.add(new[5], at: t, scale: palm)
        step = CGVector(dx: (next.x - anchor.x) / palm, dy: (next.y - anchor.y) / palm)
        anchor = next
        seen = t

        let now = classify(new, previous: pose)
        frames = now == raw ? frames + 1 : 1
        raw = now
        let pinchChange = [pose, now].contains { $0 == .pinch || $0 == .rightPinch }
        if frames >= (pinchChange ? 2 : 3) { pose = now }
    }

    var isActive: Bool { ![Pose.none, .palm, .fist].contains(pose) }
    var indexGap: Double { dist(points[4], points[8]) / palm }
}

final class GestureEngine {
    var sensitivity = 1.0
    private(set) var hands: [TrackedHand] = []
    private(set) var primary: TrackedHand?
    private(set) var isZooming = false
    private unowned let output: Output

    private var lastPose = Pose.none
    private var pressed = false
    private var pressPendingSince: Double?
    private var pinchTravel = CGVector.zero
    private var dragging = false
    private var scrolling = false
    private var swipeTravel = CGVector.zero
    private var swipeBlockedUntil = 0.0
    private var zoomBase = 0.0

    init(output: Output) { self.output = output }

    // Отпускает всё, что было нажато: рука пропала или управление выключили.
    func reset() {
        endPose()
        isZooming = false
        hands = []
        primary = nil
        lastPose = .none
    }

    func process(_ detected: [Hand], at t: Double) {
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
        // Двигаем только если рука видна и поза подтверждена этим кадром, иначе курсор дёргается.
        guard hand.seen == t, hand.raw == hand.pose else { return }
        continuePose(hand, at: t)
    }

    private func track(_ detected: [Hand], at t: Double) {
        var free = hands
        for points in detected {
            let near = free.enumerated().min { dist($0.1.points[0], points[0]) < dist($1.1.points[0], points[0]) }
            if let (i, hand) = near, dist(hand.points[0], points[0]) < 0.35 {
                free.remove(at: i)
                hand.update(points, at: t)
            } else {
                hands.append(TrackedHand(points, at: t))
            }
        }
        hands.removeAll { t - $0.seen > 0.25 }
        if let p = primary, !hands.contains(where: { $0 === p }) { primary = nil }
        // Главная — та рука, что что-то показывает; лежащая на столе не мешает.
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
        let span = dist(pinching[0].anchor, pinching[1].anchor)
        if !isZooming {
            pressPendingSince = nil
            endPose()
            isZooming = true
            zoomBase = span
        }
        if span > zoomBase * 1.18 { output.zoom(true); zoomBase = span }
        if span < zoomBase / 1.18 { output.zoom(false); zoomBase = span }
        return true
    }

    private func beginPose(_ hand: TrackedHand, at t: Double) {
        switch hand.pose {
        case .pinch:
            pinchTravel = .zero
            // Видна вторая рука: чуть ждём, вдруг это начало масштабирования двумя руками.
            if hands.contains(where: { $0 !== hand && $0.isActive }) {
                pressPendingSince = t
            } else {
                press()
            }
        case .rightPinch: output.rightClick()
        case .three: swipeTravel = .zero
        default: break
        }
    }

    private func continuePose(_ hand: TrackedHand, at t: Double) {
        let step = hand.step
        switch hand.pose {
        case .point:
            // Пальцы сближаются для щипка: притормаживаем, чтобы не промахнуться мимо кнопки.
            let slow = min(1, max(0, (hand.indexGap - 0.25) / 0.35))
            move(step, factor: slow, dragging: false)
        case .pinch:
            if let since = pressPendingSince, t - since > 0.2 { pressPendingSince = nil; press() }
            guard pressed else { return }
            if !dragging {
                pinchTravel.dx += step.dx
                pinchTravel.dy += step.dy
                dragging = hypot(pinchTravel.dx, pinchTravel.dy) > 0.15
            }
            if dragging { move(step, factor: 1, dragging: true) }
        case .two:
            // Прокрутка либо вдоль, либо поперёк: случайный уход вбок не мешает.
            let vertical = abs(step.dy) >= abs(step.dx)
            let k = 700 * sensitivity
            output.scroll(dx: vertical ? 0 : step.dx * k, dy: vertical ? step.dy * k : 0,
                          phase: scrolling ? .changed : .began)
            scrolling = true
        case .three:
            guard t > swipeBlockedUntil else { swipeTravel = .zero; return }
            swipeTravel.dx += step.dx
            swipeTravel.dy += step.dy
            let (x, y) = (swipeTravel.dx, swipeTravel.dy)
            guard max(abs(x), abs(y)) > 0.8 else { return }
            output.swipe(abs(x) > abs(y) ? (x < 0 ? .left : .right) : (y < 0 ? .up : .down))
            swipeTravel = .zero
            swipeBlockedUntil = t + 0.8
        default: break
        }
    }

    private func endPose() {
        if pressPendingSince != nil { press() }
        pressPendingSince = nil
        if pressed { output.leftUp() }
        pressed = false
        dragging = false
        if scrolling { output.scroll(dx: 0, dy: 0, phase: .ended) }
        scrolling = false
    }

    private func press() {
        output.leftDown()
        pressed = true
    }

    // Как у тачпада: медленно — точно, быстро — далеко.
    private func move(_ step: CGVector, factor: Double, dragging: Bool) {
        let speed = hypot(step.dx, step.dy) * 30 // ладоней в секунду
        let gain = 520 * sensitivity * factor * min(1.7, 0.35 + speed * 0.35)
        output.move(dx: step.dx * gain, dy: step.dy * gain, dragging: dragging)
    }
}
