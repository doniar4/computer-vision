import Foundation

// Журнал для поиска сбоев: что программа видела в каждом кадре и что сделала.
// Лежит только на этом Mac. Видео, положения курсора и содержимого экрана в нём нет.
final class Journal: Output {
    static let defaultURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("HandControl/journal.csv")

    var isOn = true
    let url: URL
    private let next: Output // кому передать действие дальше
    private let limit: Int // байт; старее одного полного файла не храним
    private var events: [String] = [] // действия за текущий кадр
    private var buffer = ""
    private var lines = 0

    init(next: Output, url: URL = Journal.defaultURL, limit: Int = 5_000_000) {
        self.next = next
        self.url = url
        self.limit = limit
    }

    static func oldURL(_ url: URL) -> URL { url.deletingPathExtension().appendingPathExtension("old.csv") }

    // MARK: Действия: записываем и передаём дальше

    private func note(_ name: String) { if events.last != name { events.append(name) } }

    func move(dx: Double, dy: Double, dragging: Bool) { next.move(dx: dx, dy: dy, dragging: dragging) }
    func leftDown() { note("down"); next.leftDown() }
    func leftUp() { note("up"); next.leftUp() }
    func rightClick() { note("right"); next.rightClick() }
    func scroll(dx: Double, dy: Double, phase: ScrollPhase) {
        if phase == .began { note("scroll") }
        next.scroll(dx: dx, dy: dy, phase: phase)
    }
    func swipe(_ direction: Swipe) { note("swipe"); next.swipe(direction) }
    func zoom(_ zoomIn: Bool) { note("zoom"); next.zoom(zoomIn) }
    func run(_ command: Command) { note(command.rawValue); next.run(command) }

    // MARK: Запись

    func session(on: Bool) {
        guard isOn else { events = []; return }
        add(on ? "# on \(ISO8601DateFormatter().string(from: Date()))" : "# off")
        flush()
    }

    // время;видна ли рука;поза;лучшая поза кадра;уверенность в щипке;касание;вылет указательного;действия
    func frame(_ hand: TrackedHand?, at t: Double) {
        defer { events = [] }
        guard isOn else { return }
        let done = events.joined(separator: "+")
        if let hand, hand.seen == t {
            let best = hand.now.indices.max { hand.now[$0] < hand.now[$1] }!
            add(String(format: "%.3f;1;%d;%d;%.2f;%.2f;%.2f;", t, hand.pose.rawValue, best,
                       hand.now[Pose.pinch.rawValue], hand.touch, hand.reach) + done)
        } else {
            add(String(format: "%.3f;0;;;;;;", t) + done)
        }
        if lines >= 30 { flush() }
    }

    private func add(_ line: String) { buffer += line + "\n"; lines += 1 }

    func flush() {
        guard !buffer.isEmpty else { return }
        let data = Data(buffer.utf8), files = FileManager.default
        buffer = ""
        lines = 0
        let size = (try? files.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        if size + data.count > limit {
            try? files.removeItem(at: Self.oldURL(url))
            try? files.moveItem(at: url, to: Self.oldURL(url))
        }
        if !files.fileExists(atPath: url.path) {
            try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            files.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }

    func erase() {
        buffer = ""
        lines = 0
        for file in [url, Self.oldURL(url)] { try? FileManager.default.removeItem(at: file) }
    }

    static func read(_ url: URL = Journal.defaultURL) -> String {
        [oldURL(url), url].compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined()
    }
}

// Разбор журнала: сколько действий прошло и где щипок был, а клика не вышло.
struct JournalReport {
    var frames = 0, seen = 0, seconds = 0.0
    var actions: [String: Int] = [:]
    var pinches = 0 // пальцы сомкнулись
    var missed: [String: Int] = [:] // из них не распознаны, по причинам
    var broken = 0 // рука пропала посреди щипка
    var quickPairs = 0 // два клика меньше чем за 0,25 с: возможно, ложный двойной

    init(_ text: String) {
        struct Row { var t: Double, seen: Bool, pose: Int, best: Int, p: Double, touch: Double, reach: Double }
        var run: [Row] = [], last: Row?, lastClick = -10.0

        func close(lost: Bool) {
            defer { run = [] }
            guard !run.isEmpty else { return }
            let pinch = Pose.pinch.rawValue, caught = run.contains { $0.pose == pinch }
            guard run.count >= 2 || caught else { return } // одиночный дрогнувший кадр
            pinches += 1
            if caught { if lost { broken += 1 }; return }
            let reason: String
            if lost { reason = "рука пропала из виду" }
            else if run.allSatisfy({ $0.reach <= 1.1 }) { reason = "указательный слишком согнут" }
            else {
                let names = Dictionary(grouping: run, by: \.best).max { $0.value.count < $1.value.count }!
                reason = names.key == pinch ? "слишком короткий щипок" : "принят за другое: «\(Pose(rawValue: names.key)?.title ?? "?")»"
            }
            missed[reason, default: 0] += 1
        }

        for line in text.split(separator: "\n") {
            if line.hasPrefix("#") { close(lost: false); last = nil; continue }
            let c = line.split(separator: ";", omittingEmptySubsequences: false)
            guard c.count == 8, let t = Double(c[0]) else { continue }
            let row = Row(t: t, seen: c[1] == "1", pose: Int(c[2]) ?? 0, best: Int(c[3]) ?? 0,
                          p: Double(c[4]) ?? 0, touch: Double(c[5]) ?? 9, reach: Double(c[6]) ?? 0)
            frames += 1
            if row.seen { seen += 1 }
            if let last, t - last.t < 1, t > last.t { seconds += t - last.t }
            for event in c[7].split(separator: "+") {
                actions[String(event), default: 0] += 1
                if event == "down" {
                    if t - lastClick < 0.25 { quickPairs += 1 }
                    lastClick = t
                }
            }
            // Кулак и большой палец тоже сводят кончики, их щипком не считаем.
            let other = [Pose.fist, .thumb].map(\.rawValue).contains(row.pose)
            if row.seen, row.touch < 0.28, !other { run.append(row) } else { close(lost: !row.seen) }
            last = row
        }
        close(lost: false)
    }

    var text: String {
        guard frames > 0 else { return "Журнал пуст: включите управление и поработайте жестами." }
        let names = ["down": "нажатий левой", "right": "правых кликов", "scroll": "прокруток", "swipe": "жестов тремя пальцами",
                     "zoom": "шагов масштаба", "back": "назад", "forward": "вперёд", "desktop": "показов рабочего стола",
                     "nextTab": "следующих вкладок", "previousTab": "предыдущих вкладок", "apps": "открытий списка программ",
                     "minimize": "свёрнутых окон", "louder": "шагов громче", "quieter": "шагов тише", "playPause": "пауз и пусков"]
        var out = [String(format: "Записано %.0f %@, %.0f кадров в секунду, рука видна в %d%% кадров",
                          seconds < 120 ? seconds : seconds / 60, seconds < 120 ? "с" : "мин", Double(frames) / max(seconds, 0.1), seen * 100 / frames)]
        out += names.sorted { $0.key < $1.key }.compactMap { key, name in actions[key].map { "  \(name): \($0)" } }
        let lost = missed.values.reduce(0, +)
        out.append("Щипков: \(pinches), распознано \(pinches - lost), пропущено \(lost)")
        out += missed.sorted { $0.value > $1.value }.map { "  \($0.key): \($0.value)" }
        if broken > 0 { out.append("Рука пропала посреди щипка: \(broken)") }
        if quickPairs > 0 { out.append("Двойные клики быстрее 0,25 с (возможно, ложные): \(quickPairs)") }
        return out.joined(separator: "\n")
    }
}
