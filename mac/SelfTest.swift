import AppKit
import Vision

// Проверка без камеры и без настоящих кликов: рисуем движения руки и смотрим, что сделал бы движок.
private final class Log: Output {
    var events: [String] = []
    var moved = CGVector.zero
    var scrolled = CGVector.zero
    func move(dx: Double, dy: Double, dragging: Bool) {
        moved.dx += dx; moved.dy += dy
        if dragging, events.last != "drag" { events.append("drag") }
    }
    func leftDown() { events.append("down") }
    func leftUp() { events.append("up") }
    func rightClick() { events.append("right") }
    func scroll(dx: Double, dy: Double, phase: ScrollPhase) {
        scrolled.dx += dx; scrolled.dy += dy
        if phase != .changed { events.append(phase == .began ? "scroll" : "scrollEnd") }
    }
    func swipe(_ direction: Swipe) { events.append(direction.rawValue) }
    func zoom(_ zoomIn: Bool) { if events.last != (zoomIn ? "in" : "out") { events.append(zoomIn ? "in" : "out") } }
}

private func makeHand(_ pose: Pose, x: Double, y: Double) -> Hand {
    let size = 0.2
    var p = [CGPoint](repeating: .zero, count: 21)
    let straight: Int
    switch pose {
    case .point: straight = 1
    case .two: straight = 2
    case .three: straight = 3
    case .fist: straight = 0
    default: straight = 4
    }
    p[4] = straight == 4 ? CGPoint(x: -1.1, y: -0.8) : CGPoint(x: -0.1, y: -0.8)
    for f in 0..<4 {
        let fx = -0.3 + Double(f) * 0.2, up = f < straight
        p[5 + f * 4] = CGPoint(x: fx, y: -1)
        p[6 + f * 4] = CGPoint(x: fx, y: -1.4)
        p[7 + f * 4] = CGPoint(x: fx, y: up ? -1.7 : -1.1)
        p[8 + f * 4] = CGPoint(x: fx, y: up ? -1.95 : -0.8)
    }
    if pose == .pinch { p[4] = CGPoint(x: -0.6, y: -1.4); p[8] = CGPoint(x: -0.55, y: -1.45) }
    if pose == .rightPinch { p[4] = CGPoint(x: -0.3, y: -1.5); p[12] = CGPoint(x: -0.25, y: -1.5); p[8].x = -0.7 }
    return p.map { CGPoint(x: x + $0.x * size, y: y + $0.y * size) }
}

func runSelfTest() -> Bool {
    var ok = true
    // Каждый шаг: поза, кадров, сдвиг за шаг по x и y. nil — руки в кадре нет.
    func check(_ name: String, _ steps: [(Pose?, Int, Double, Double)], _ expected: [String],
               _ extra: (CGVector, CGVector) -> Bool = { _, _ in true }) {
        let log = Log(), engine = GestureEngine(output: log)
        var x = 0.9, y = 0.6, t = 0.0
        for (pose, frames, dx, dy) in steps {
            for _ in 0..<frames {
                t += 1.0 / 30
                x += dx / Double(frames); y += dy / Double(frames)
                engine.process(pose.map { [makeHand($0, x: x, y: y)] } ?? [], at: t)
            }
        }
        let pass = log.events == expected && extra(log.moved, log.scrolled)
        ok = ok && pass
        print(pass ? "✓" : "✗", name, log.events, "курсор", Int(log.moved.dx), Int(log.moved.dy),
              "прокрутка", Int(log.scrolled.dx), Int(log.scrolled.dy))
    }
    let point: (Pose?, Int, Double, Double) = (.point, 10, 0, 0)
    check("курсор вправо", [point, (.point, 20, 0.3, 0)], []) { m, _ in m.dx > 300 && abs(m.dy) < 5 }
    check("клик не сдвигает курсор", [point, (.pinch, 6, 0.01, 0), point], ["down", "up"]) { m, _ in abs(m.dx) < 5 }
    check("двойной клик", [point, (.pinch, 4, 0, 0), (.point, 4, 0, 0), (.pinch, 4, 0, 0), point], ["down", "up", "down", "up"])
    check("перетаскивание", [point, (.pinch, 20, 0.3, 0), point], ["down", "drag", "up"]) { m, _ in m.dx > 200 }
    check("рука пропала при перетаскивании", [point, (.pinch, 20, 0.2, 0), (nil, 15, 0, 0)], ["down", "drag", "up"])
    check("правый клик", [point, (.rightPinch, 8, 0, 0), point], ["right"])
    check("прокрутка вниз рукой", [(.two, 10, 0, 0), (.two, 20, 0, 0.2), (.palm, 6, 0, 0)], ["scroll", "scrollEnd"]) { m, s in s.dy > 200 && s.dx == 0 && m.dx == 0 }
    check("три пальца влево", [(.three, 8, 0, 0), (.three, 15, -0.3, 0)], ["left"])
    check("три пальца вправо", [(.three, 8, 0, 0), (.three, 15, 0.3, 0)], ["right"])
    check("три пальца вверх", [(.three, 8, 0, 0), (.three, 15, 0, -0.3)], ["up"])
    check("три пальца вниз", [(.three, 8, 0, 0), (.three, 15, 0, 0.3)], ["down"])
    check("ладонь и кулак ничего не делают", [(.palm, 20, 0.4, 0.1), (.fist, 20, -0.4, 0)], []) { m, _ in m.dx == 0 }
    check("дрогнувший кадр не кликает", [point, (.pinch, 1, 0, 0), point], [])

    func zoom(_ name: String, from a: Double, to b: Double, _ expected: [String]) {
        let log = Log(), engine = GestureEngine(output: log)
        var t = 0.0
        func frame(_ l: Pose, _ r: Pose, _ gap: Double) {
            t += 1.0 / 30
            engine.process([makeHand(l, x: 0.9 - gap / 2, y: 0.6), makeHand(r, x: 0.9 + gap / 2, y: 0.6)], at: t)
        }
        for _ in 0..<10 { frame(.point, .point, a) }
        for _ in 0..<3 { frame(.pinch, .point, a) } // руки сводят пальцы не одновременно
        for i in 0...30 { frame(.pinch, .pinch, a + (b - a) * Double(i) / 30) }
        for _ in 0..<4 { frame(.pinch, .palm, b) }
        for _ in 0..<10 { frame(.palm, .palm, b) }
        let pass = log.events == expected
        ok = ok && pass
        print(pass ? "✓" : "✗", name, log.events)
    }
    zoom("две руки в стороны", from: 0.5, to: 1.1, ["in"])
    zoom("две руки навстречу", from: 1.1, to: 0.5, ["out"])
    print(ok ? "Все проверки пройдены" : "Есть ошибки")
    return ok
}

// --image a.jpg b.jpg: что видит распознавание на настоящих фото.
func describeImages(_ paths: ArraySlice<String>) {
    let detector = HandDetector()
    for path in paths {
        guard let image = NSImage(contentsOfFile: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            print(path, "не открывается"); continue
        }
        let hands = detector.hands(using: VNImageRequestHandler(cgImage: image), aspect: Double(image.width) / Double(image.height))
        print((path as NSString).lastPathComponent, hands.map { classify($0, previous: .none).rawValue })
    }
}
