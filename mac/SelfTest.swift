import AppKit
import Vision

// Проверка без камеры и без настоящих кликов: водим рукой и смотрим, что сделал бы движок.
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
    func run(_ command: Command) {
        // Громкость идёт шагами, их число неважно. Остальное должно сработать ровно столько раз, сколько просили.
        if [.louder, .quieter].contains(command), events.last == command.rawValue { return }
        events.append(command.rawValue)
    }
    func zoom(_ zoomIn: Bool) { if events.last != (zoomIn ? "in" : "out") { events.append(zoomIn ? "in" : "out") } }
}

// Формы рук с настоящих фото: x и y каждой точки, ладонь длиной около единицы.
private let shapes: [Pose: [Double]] = [
    .point: [
        -0.0, 0.0, -0.41, -0.27, -0.73, -0.69, -0.67, -1.13, -0.25, -1.43, -0.45, -1.04, -0.42, -1.83,
        -0.38, -2.22, -0.33, -2.63, -0.16, -1.03, -0.1, -1.61, -0.22, -1.1, -0.3, -0.74, 0.13, -0.92, 0.13,
        -1.31, -0.06, -0.82, -0.06, -0.55, 0.47, -0.77, 0.43, -1.12, 0.2, -0.79, 0.14, -0.58,
    ],
    .two: [
        0.0, 0.0, -0.3, -0.17, -0.5, -0.47, -0.41, -0.74, -0.19, -1.0, -0.38, -1.0, -0.57, -1.44, -0.68,
        -1.71, -0.78, -2.03, -0.11, -1.06, -0.1, -1.58, -0.08, -1.96, -0.06, -2.28, 0.15, -0.95, -0.04,
        -1.11, -0.15, -0.74, -0.23, -0.49, 0.35, -0.84, 0.15, -0.87, -0.01, -0.62, -0.14, -0.38,
    ],
    .three: [
        0.0, 0.0, -0.25, -0.21, -0.28, -0.58, -0.01, -0.84, 0.28, -1.04, -0.33, -1.01, -0.52, -1.45, -0.63,
        -1.72, -0.74, -1.98, -0.07, -1.07, -0.14, -1.58, -0.16, -1.86, -0.17, -2.09, 0.12, -1.0, 0.24,
        -1.42, 0.29, -1.66, 0.25, -1.52, 0.29, -0.81, 0.29, -0.99, 0.21, -0.84, 0.14, -0.68,
    ],
    .pinch: [
        -0.0, 0.0, -0.34, -0.19, -0.62, -0.41, -0.84, -0.59, -0.92, -0.85, -0.23, -0.89, -0.38, -1.14,
        -0.63, -1.01, -0.79, -0.8, -0.11, -1.03, -0.15, -1.57, -0.2, -1.91, -0.24, -2.18, 0.07, -1.05, 0.08,
        -1.52, 0.08, -1.88, 0.04, -2.13, 0.26, -0.96, 0.4, -1.26, 0.49, -1.53, 0.59, -1.82,
    ],
    .horns: [
        -0.0, 0.0, -0.29, -0.15, -0.35, -0.53, -0.19, -0.9, -0.16, -1.22, -0.41, -1.03, -0.4, -1.45, -0.39,
        -1.74, -0.38, -2.08, -0.1, -1.02, -0.05, -1.21, -0.04, -0.8, -0.09, -0.48, 0.16, -0.94, 0.22, -1.12,
        0.13, -0.76, -0.04, -0.42, 0.36, -0.84, 0.53, -1.09, 0.66, -1.3, 0.82, -1.56,
    ],
    .thumb: [
        0.0, 0.0, -0.53, -0.41, -1.03, -0.87, -1.48, -1.2, -2.02, -1.25, -0.59, -1.13, -0.21, -2.03, -0.18,
        -1.75, -0.31, -1.42, -0.19, -0.98, 0.21, -1.9, 0.2, -1.59, 0.06, -1.31, 0.21, -0.82, 0.59, -1.67,
        0.54, -1.4, 0.41, -1.14, 0.58, -0.66, 0.86, -1.27, 0.79, -1.13, 0.69, -0.92,
    ],
    .call: [
        0.0, 0.0, -0.37, -0.33, -0.57, -0.73, -0.78, -1.06, -1.14, -1.15, -0.46, -1.05, -0.16, -1.38, -0.03,
        -1.25, -0.07, -1.1, -0.17, -0.99, 0.11, -1.34, 0.23, -1.25, 0.19, -1.1, 0.15, -0.9, 0.33, -1.35,
        0.43, -1.27, 0.41, -1.1, 0.48, -0.8, 0.59, -1.27, 0.68, -1.53, 0.75, -1.82,
    ],
    .palm: [
        0.0, 0.0, -0.35, -0.13, -0.64, -0.46, -0.93, -0.68, -1.16, -0.84, -0.37, -1.02, -0.52, -1.46, -0.58,
        -1.73, -0.6, -2.0, -0.1, -1.05, -0.14, -1.59, -0.14, -1.92, -0.14, -2.18, 0.12, -0.97, 0.17, -1.43,
        0.21, -1.78, 0.23, -2.07, 0.35, -0.8, 0.56, -1.08, 0.72, -1.28, 0.83, -1.47,
    ],
    .fist: [
        -0.0, 0.0, -0.48, -0.3, -0.78, -0.63, -0.92, -1.04, -0.74, -1.45, -0.47, -1.0, -0.54, -1.25, -0.58,
        -0.91, -0.53, -0.76, -0.16, -0.99, -0.3, -1.27, -0.34, -0.76, -0.27, -0.68, 0.12, -0.95, -0.01,
        -1.21, -0.09, -0.69, -0.01, -0.61, 0.51, -0.79, 0.29, -1.07, 0.14, -0.69, 0.21, -0.59,
    ],
]

private func shape(_ pose: Pose) -> [CGPoint] {
    var v = shapes[pose == .four ? .palm : pose]!
    if pose == .four { v.replaceSubrange(2..<10, with: [-0.3, -0.15, -0.4, -0.5, -0.15, -0.7, 0.1, -0.75]) } // большой палец поперёк ладони
    let p = (0..<21).map { CGPoint(x: v[$0 * 2], y: v[$0 * 2 + 1]) }
    let c = [5, 9, 13, 17].reduce(CGPoint.zero) { CGPoint(x: $0.x + p[$1].x / 4, y: $0.y + p[$1].y / 4) }
    return p.map { CGPoint(x: $0.x - c.x, y: $0.y - c.y) }
}

// Одна рука, которую ведут по кадру. Поза меняется за три кадра, точки слегка шумят.
private struct Actor {
    var x: Double, y: Double
    var form = shape(.palm)
    var noise = 0.012 // в длинах ладони

    mutating func hand(_ pose: Pose) -> Hand {
        let goal = shape(pose), size = 0.16
        form = zip(form, goal).map { CGPoint(x: $0.x + ($1.x - $0.x) * 0.5, y: $0.y + ($1.y - $0.y) * 0.5) }
        return Hand(points: form.map {
            CGPoint(x: x + ($0.x + .random(in: -noise...noise)) * size, y: y + ($0.y + .random(in: -noise...noise)) * size)
        })
    }
}

func runSelfTest() -> Bool {
    let model = PoseModel.loadBase(), aspect = 4.0 / 3
    var ok = true
    func result(_ pass: Bool, _ name: String, _ details: Any...) {
        ok = ok && pass
        print(pass ? "✓" : "✗", name, details.map { "\($0)" }.joined(separator: " "))
    }

    // Каждый шаг: поза, кадров, сдвиг за шаг по x и y в длинах ладони. nil — руки в кадре нет.
    func check(_ name: String, _ steps: [(Pose?, Int, Double, Double)], _ expected: [String], from start: (Double, Double) = (0.67, 0.55),
               _ extra: (CGVector, CGVector) -> Bool = { _, _ in true }) {
        let log = Log(), engine = GestureEngine(model: model, output: log)
        var actor = Actor(x: start.0, y: start.1), t = 0.0
        for (pose, frames, dx, dy) in steps {
            for _ in 0..<frames {
                t += 1.0 / 30
                actor.x += dx * 0.16 / Double(frames); actor.y += dy * 0.16 / Double(frames)
                engine.process(pose.map { [actor.hand($0)] } ?? [], aspect: aspect, at: t)
            }
        }
        result(log.events == expected && extra(log.moved, log.scrolled), name, log.events, "курсор", Int(log.moved.dx), Int(log.moved.dy),
               "прокрутка", Int(log.scrolled.dx), Int(log.scrolled.dy))
    }
    let point: (Pose?, Int, Double, Double) = (.point, 12, 0, 0)
    check("неподвижная рука не дрожит", [point, (.point, 150, 0, 0)], []) { m, _ in hypot(m.dx, m.dy) < 15 }
    check("два с половиной хода ладони — больше половины экрана", [point, (.point, 25, 2.5, 0)], []) { m, _ in m.dx > 750 && abs(m.dy) < 40 }
    check("клик не сдвигает курсор", [point, (.pinch, 9, 0, 0), point], ["down", "up"]) { m, _ in hypot(m.dx, m.dy) < 15 }
    check("двойной клик", [point, (.pinch, 6, 0, 0), (.point, 6, 0, 0), (.pinch, 6, 0, 0), point], ["down", "up", "down", "up"])
    check("перетаскивание", [point, (.pinch, 8, 0, 0), (.pinch, 25, 2, 0), point], ["down", "drag", "up"]) { m, _ in m.dx > 400 }
    check("рука пропала при перетаскивании", [point, (.pinch, 25, 1.5, 0), (nil, 15, 0, 0)], ["down", "drag", "up"])
    check("долгий щипок — правый клик", [point, (.pinch, 40, 0, 0), point], ["right"]) { m, _ in hypot(m.dx, m.dy) < 15 }
    check("щипок с дрожью руки остаётся кликом", [point, (.pinch, 4, 0.05, 0), (.pinch, 4, -0.05, 0.04), point], ["down", "up"])
    check("большой палец вверх — вперёд, один раз", [(.fist, 8, 0, 0), (.thumb, 60, 0, 0), (.fist, 8, 0, 0)], ["forward"])
    check("большой палец мельком ничего не делает", [(.fist, 8, 0, 0), (.thumb, 10, 0, 0), (.fist, 8, 0, 0)], [])
    check("звонок вверх — громче", [(.fist, 8, 0, 0), (.call, 8, 0, 0), (.call, 25, 0, -1.2), (.fist, 8, 0, 0)], ["louder"])
    check("звонок вниз — тише", [(.fist, 8, 0, 0), (.call, 8, 0, 0), (.call, 25, 0, 1.2), (.fist, 8, 0, 0)], ["quieter"])
    check("четыре пальца влево — следующая вкладка", [(.fist, 6, 0, 0), (.four, 10, 0, 0), (.four, 12, -0.9, 0), (.fist, 8, 0, 0)], ["nextTab"])
    check("четыре пальца вправо — предыдущая вкладка", [(.fist, 6, 0, 0), (.four, 10, 0, 0), (.four, 12, 0.9, 0), (.fist, 8, 0, 0)], ["previousTab"])
    check("четыре пальца вверх — программы", [(.fist, 6, 0, 0), (.four, 10, 0, 0), (.four, 12, 0, -0.9), (.fist, 8, 0, 0)], ["apps"])
    check("расслабленную ладонь сразу увели — вкладки на месте", [point, (.four, 12, 1.6, 0), point], [])
    check("рука отдохнула и вернулась — вкладки на месте", [point, (.four, 60, 0, 0), (.four, 12, -1, 0), point], [])
    check("четыре пальца дважды — две вкладки", [(.fist, 6, 0, 0), (.four, 10, 0, 0), (.four, 12, -0.9, 0), (.four, 25, 0, 0), (.four, 14, -1.2, 0), (.fist, 8, 0, 0)], ["nextTab", "nextTab"])
    check("рука возвращается после свайпа — лишнего нет", [(.fist, 6, 0, 0), (.three, 10, 0, 0), (.three, 12, -0.9, 0), (.three, 5, 0, 0), (.three, 15, 1.1, 0), (.fist, 8, 0, 0)], ["left"])
    check("звонок — рабочий стол", [(.fist, 8, 0, 0), (.call, 40, 0, 0), (.fist, 8, 0, 0)], ["desktop"])
    check("кисть чуть съехала при щипке — курсор остаётся на кнопке", [point, (.pinch, 3, 0.06, 0.05), (.pinch, 6, 0, 0), point], ["down", "up"]) { m, _ in hypot(m.dx, m.dy) < 10 }
    check("разжатие щипка не даёт правый клик", [point, (.pinch, 8, 0, 0), (.horns, 4, 0, 0), point], ["down", "up"])
    check("правый клик рожками", [point, (.horns, 12, 0, 0), point], ["right"]) { m, _ in hypot(m.dx, m.dy) < 15 }
    check("прокрутка вниз", [(.two, 10, 0, 0), (.two, 20, 0, 1), (.fist, 8, 0, 0)], ["scroll", "scrollEnd"]) { m, s in s.dy > 400 && abs(s.dx) < 60 && m.dx == 0 }
    check("прокрутка вверх", [(.two, 10, 0, 0), (.two, 20, 0, -1), (.fist, 8, 0, 0)], ["scroll", "scrollEnd"]) { _, s in s.dy < -400 }
    check("три пальца влево", [(.fist, 6, 0, 0), (.three, 10, 0, 0), (.three, 12, -0.9, 0), (.fist, 8, 0, 0)], ["left"])
    check("три пальца вправо", [(.fist, 6, 0, 0), (.three, 10, 0, 0), (.three, 12, 0.9, 0), (.fist, 8, 0, 0)], ["right"])
    check("три пальца вверх", [(.fist, 6, 0, 0), (.three, 10, 0, 0), (.three, 12, 0, -0.9), (.fist, 8, 0, 0)], ["up"])
    check("три пальца вниз", [(.fist, 6, 0, 0), (.three, 10, 0, 0), (.three, 12, 0, 0.9), (.fist, 8, 0, 0)], ["down"])
    check("долгое движение листает два стола", [(.fist, 6, 0, 0), (.three, 10, 0, 0), (.three, 45, -2.6, 0), (.fist, 8, 0, 0)], ["left", "left"], from: (1, 0.55))
    check("распрямление пальцев ничего не листает", [(.fist, 8, 0, 0), (.three, 25, 0, 0), (.fist, 8, 0, 0)], [])
    check("распрямление пальцев не прокручивает", [(.fist, 8, 0, 0), (.two, 25, 0, 0), (.fist, 8, 0, 0)], ["scroll", "scrollEnd"]) { _, s in abs(s.dy) < 60 }
    check("ладонь и кулак ничего не делают", [(.palm, 20, 2, 0.5), (.fist, 20, -2, 0)], []) { m, _ in m.dx == 0 }
    check("дрогнувший кадр не кликает", [point, (.pinch, 1, 0, 0), point], [])
    // Рука дошла до края и замерла: курсор и страница продолжают движение.
    check("у правого края курсор едет дальше", [point, (.point, 10, 1.6, 0), (.point, 40, 0, 0)], [], from: (0.95, 0.55)) { m, _ in m.dx > 1000 }
    check("у нижнего края прокрутка идёт дальше", [(.two, 10, 0, 0), (.two, 10, 0, 1.2), (.two, 40, 0, 0), (.fist, 8, 0, 0)],
          ["scroll", "scrollEnd"], from: (0.67, 0.62)) { _, s in s.dy > 1400 }
    check("назад от края — сразу назад", [point, (.point, 10, 1.6, 0), (.point, 12, -1.2, 0), (.point, 20, 0, 0)], [], from: (0.95, 0.55)) { m, _ in m.dx < 700 }
    check("рука просто лежит у края", [(.point, 90, 0, 0)], [], from: (1.15, 0.55)) { m, _ in abs(m.dx) < 15 }

    func zoom(_ name: String, from a: Double, to b: Double, _ expected: [String]) {
        let log = Log(), engine = GestureEngine(model: model, output: log)
        var left = Actor(x: 0, y: 0.55), right = Actor(x: 0, y: 0.55), t = 0.0
        func frame(_ l: Pose, _ r: Pose, _ gap: Double) {
            t += 1.0 / 30
            left.x = 0.67 - gap / 2; right.x = 0.67 + gap / 2
            engine.process([left.hand(l), right.hand(r)], aspect: aspect, at: t)
        }
        for _ in 0..<12 { frame(.point, .point, a) }
        for _ in 0..<3 { frame(.pinch, .point, a) } // руки сводят пальцы не одновременно
        for i in 0...30 { frame(.pinch, .pinch, a + (b - a) * Double(i) / 30) }
        for _ in 0..<4 { frame(.pinch, .palm, b) }
        for _ in 0..<10 { frame(.palm, .palm, b) }
        result(log.events == expected, name, log.events)
    }
    // Руки с настоящих фото, у многих палец смотрит в камеру и кажется коротким. Курсор всё равно должен ехать.
    let pointing = (try? Lesson.baseSamples().filter { $0.pose == .point }) ?? []
    let moving = pointing.filter { sample in
        let log = Log(), engine = GestureEngine(model: model, output: log)
        for i in 0..<60 {
            let hand = Hand(points: sample.q.map { CGPoint(x: 0.5 + Double(i) * 0.16 / 30 + Double($0.x) * 0.16, y: 0.65 + Double($0.y) * 0.16) })
            engine.process([hand], aspect: aspect, at: Double(i) / 30)
        }
        return log.moved.dx > 400
    }
    result(pointing.count == 160 && moving.count >= 148, "курсор слушается разных рук", moving.count, "из", pointing.count)

    // Две ладони: пауза музыки один раз. Одна ладонь — ничего.
    let palmsLog = Log(), palmsEngine = GestureEngine(model: model, output: palmsLog)
    var first = Actor(x: 0.35, y: 0.55), second = Actor(x: 0.95, y: 0.55)
    for i in 0..<60 { palmsEngine.process([first.hand(.palm)] + (i > 15 ? [second.hand(.palm)] : []), aspect: aspect, at: Double(i) / 30) }
    result(palmsLog.events == ["playPause"], "две ладони — пауза музыки", palmsLog.events)

    // Щипок закрывает часть пальцев: Vision теряет их, но нажатие пропасть не должно.
    for lost in [[16, 19, 20], [12, 16, 20], [15, 16, 18, 19, 20]] {
        let log = Log(), engine = GestureEngine(model: model, output: log)
        var actor = Actor(x: 0.67, y: 0.55), t = 0.0
        for (pose, frames) in [(Pose.point, 12), (.pinch, 9), (.point, 12)] {
            for _ in 0..<frames {
                t += 1.0 / 30
                var hand = actor.hand(pose)
                if pose == .pinch { for j in lost { hand.sure[j] = 0; hand.points[j] = .zero } }
                engine.process([hand], aspect: aspect, at: t)
            }
        }
        result(log.events == ["down", "up"], "клик, когда не видно точек \(lost)", log.events)
    }

    // Рисунок, который едет на дробное число пикселей: сдвиг должен найтись точно.
    var flow = PalmFlow()
    func picture(_ dx: Double, _ dy: Double) -> [UInt8] {
        (0..<240 * 320).map { i in
            let x = Double(i % 320) - dx, y = Double(i / 320) - dy
            return UInt8(128 + 40 * sin(x / 9) * cos(y / 7) + 30 * sin((x + y) / 13))
        }
    }
    flow.load(picture(0, 0), 320, 240, 320)
    flow.load(picture(3.4, -1.7), 320, 240, 320)
    let found = flow.shift(from: CGPoint(x: 160, y: 120), radius: 60, guess: CGVector(dx: 1, dy: 1))
    result(found.map { hypot($0.dx - 3.4, $0.dy + 1.7) < 0.15 } ?? false, "точный сдвиг по рисунку", found as Any)

    // Урок: рука, чьи щипки исходная сеть путает, после обучения распознаётся лучше.
    let lesson = Lesson()
    var pupil = Actor(x: 0.67, y: 0.55), time = 0.0, finished = false
    pupil.noise = 0.03
    while time < 200, !finished {
        time += 1.0 / 30
        if case .finished = lesson.feed([pupil.hand(lesson.wanted)], at: time) { finished = true }
    }
    result(finished && lesson.samples.allSatisfy { $0.count > 60 }, "урок записывает все жесты", lesson.samples.map(\.count))
    // Журнал: два клика, один щипок с потерянной рукой, один — с чужими вероятностями.
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("journal-\(UUID().uuidString).csv")
    let quiet = Log(), journal = Journal(next: quiet, url: file), logged = GestureEngine(model: model, output: journal)
    var writer = Actor(x: 0.67, y: 0.55), clock = 0.0
    journal.session(on: true)
    for (pose, frames) in [(Pose.point, 12), (.pinch, 8), (.point, 12), (.pinch, 8), (.point, 12)] {
        for _ in 0..<frames {
            clock += 1.0 / 30
            logged.process([writer.hand(pose)], aspect: aspect, at: clock)
            journal.frame(logged.primary, at: clock)
        }
    }
    journal.session(on: false)
    let report = JournalReport(Journal.read(file))
    result(quiet.events == ["down", "up", "down", "up"] && report.actions["down"] == 2 && report.pinches == 2 && report.missed.isEmpty
           && report.frames == 52, "журнал считает клики и не мешает им", report.text.replacingOccurrences(of: "\n", with: "; "))
    let p = Pose.point.rawValue, bad = """
        # on
        1.000;1;\(p);\(p);0.05;0.10;1.60;
        1.033;1;\(p);\(p);0.05;0.10;1.60;
        1.066;1;\(p);\(p);0.05;0.70;1.60;
        1.100;1;\(p);\(p);0.05;0.10;1.60;
        1.133;1;\(p);\(p);0.05;0.10;1.60;
        1.166;0;;;;;;
        1.200;1;\(p);\(p);0.05;0.10;1.60;
        1.233;1;\(p);\(p);0.05;0.70;1.60;
        """
    let failures = JournalReport(bad)
    result(failures.pinches == 2 && failures.missed.count == 2 && failures.missed["рука пропала из виду"] == 1, "журнал называет причину сбоя", failures.missed)
    let small = Journal(next: quiet, url: file, limit: 400)
    for _ in 0..<20 { small.session(on: true) }
    let size = (try? Data(contentsOf: file).count) ?? 0
    let mode = (try? FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int) ?? 0
    small.erase()
    result(size > 0 && size <= 400 && mode == 0o600 && Journal.read(file).isEmpty, "журнал не растёт, закрыт от других и стирается", size)
    zoom("две руки в стороны", from: 0.4, to: 0.9, ["in"])
    zoom("две руки навстречу", from: 0.9, to: 0.4, ["out"])
    print(ok ? "Все проверки пройдены" : "Есть ошибки")
    return ok
}

// --image a.jpg b.jpg: что видит программа на настоящих фото.
func describeImages(_ paths: ArraySlice<String>) {
    let detector = HandDetector(), model = PoseModel.load()
    for path in paths {
        guard let image = NSImage(contentsOfFile: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            print(path, "не открывается"); continue
        }
        let hands = detector.hands(using: VNImageRequestHandler(cgImage: image), aspect: Double(image.width) / Double(image.height))
        let names = hands.map { hand -> String in
            model.best(features(canonical(hand.points))).title
        }
        print((path as NSString).lastPathComponent, names)
    }
}
