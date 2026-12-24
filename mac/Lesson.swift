import Foundation

// Урок: показываем жест, записываем точки руки и доучиваем сеть. Видео не сохраняется.
final class Lesson {
    struct Step { var pose: Pose, title: String }

    static let steps = [
        Step(pose: .point, title: "Поднимите указательный палец"),
        Step(pose: .point, title: "Указательный поднят, большой отведён в сторону"),
        Step(pose: .point, title: "Направьте указательный прямо на экран"),
        Step(pose: .pinch, title: "Сведите большой и указательный, держите"),
        Step(pose: .pinch, title: "Щипок ещё раз, остальные пальцы прижмите"),
        Step(pose: .two, title: "Поднимите два пальца: указательный и средний"),
        Step(pose: .three, title: "Поднимите три пальца"),
        Step(pose: .horns, title: "Поднимите указательный и мизинец"),
        Step(pose: .thumb, title: "Поднимите только большой палец"),
        Step(pose: .call, title: "Отведите большой и мизинец, остальные прижмите"),
        Step(pose: .palm, title: "Раскройте ладонь"),
        Step(pose: .fist, title: "Сожмите кулак"),
    ]
    static let pause = 2.5 // время, чтобы поменять жест
    static let record = 4.0

    enum Event {
        case show(text: String, symbol: String, part: Double)
        case finished
    }

    private var index = 0
    private var startedAt: Double?
    private var recorded = 0.0 // время, пока рука была видна
    private var last = 0.0
    private(set) var samples: [[Sample]] = Array(repeating: [], count: Lesson.steps.count)

    var wanted: Pose { Self.steps[min(index, Self.steps.count - 1)].pose }

    func feed(_ hands: [Hand], at t: Double) -> Event {
        guard index < Self.steps.count else { return .finished }
        let step = Self.steps[index], start = startedAt ?? t
        startedAt = start
        let number = "\(index + 1) из \(Self.steps.count)"
        defer { last = t }
        if t - start < Self.pause {
            return .show(text: "\(number). \(step.title)", symbol: step.pose.symbol, part: 0)
        }
        // Показывает жест та рука, что выше; время идёт, только пока её видно.
        let hand = hands.filter(\.isClear).min { $0.points[9].y < $1.points[9].y }
        if let hand {
            samples[index].append(Sample(name: "я", pose: step.pose, q: canonical(hand.points)))
            recorded += min(t - last, 0.1)
        }
        if recorded >= Self.record {
            index += 1
            startedAt = nil
            recorded = 0
            if index == Self.steps.count { return .finished }
        }
        let text = hand == nil ? "Не вижу руку: поверните её к камере" : "Записываю. Медленно двигайте и чуть поворачивайте кисть"
        return .show(text: "\(number). \(text)", symbol: step.pose.symbol, part: recorded / Self.record)
    }

    struct Report { var before: Double, after: Double, kept: Bool }

    // Последняя четверть каждой записи в обучении не участвует: по ней честно видно, стало ли лучше.
    static func learn(_ samples: [[Sample]], base: [Sample]) throws -> (PoseModel, Report) {
        let old = PoseModel.loadBase()
        let study = samples.flatMap { $0.prefix($0.count * 3 / 4) }, exam = samples.flatMap { $0.suffix($0.count - $0.count * 3 / 4) }
        let trial = Trainer.train(old, base: base, own: study, steps: 2500, rate: 0.001)
        let before = Trainer.accuracy(old, exam), after = Trainer.accuracy(trial, exam)
        // Берём новую сеть, только если она лучше на вашей руке и не разучилась понимать остальные.
        let kept = after > before && Trainer.accuracy(trial, base) > Trainer.accuracy(old, base) - 0.03
        if kept {
            try FileManager.default.createDirectory(at: PoseModel.personalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(trial).write(to: PoseModel.personalURL, options: .atomic)
        }
        return (kept ? trial : PoseModel.load(), Report(before: before, after: after, kept: kept))
    }

    static func baseSamples() throws -> [Sample] {
        let url = Bundle.main.url(forResource: "PoseSamples", withExtension: "json")!
        return try JSONDecoder().decode(SampleFile.self, from: Data(contentsOf: url)).samples
    }
}
