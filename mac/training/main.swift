import Foundation

// Обучение исходной модели. Вход — текст: «класс файл проход номер_руки 21×(x y уверенность)».
// swiftc -Ounchecked main.swift ../PoseModel.swift ../Trainer.swift -o train
// ./train точки.txt ../PoseModel.json ../PoseSamples.json
// Файлы из папки h/ в обучении не участвуют: на них считается точность.
//
// ./train --refine ../PoseSamples.json ../PoseModel.json доучивает готовую модель на примерах из программы.
func save(_ model: PoseModel, _ path: String) {
    var model = model
    for n in model.layers.indices {
        model.layers[n].weights = model.layers[n].weights.map { ($0 * 10000).rounded() / 10000 }
        model.layers[n].bias = model.layers[n].bias.map { ($0 * 10000).rounded() / 10000 }
    }
    try! JSONEncoder().encode(model).write(to: URL(fileURLWithPath: path))
}
if CommandLine.arguments[1] == "--refine" {
    func read<T: Decodable>(_ type: T.Type, _ n: Int) -> T {
        try! JSONDecoder().decode(type, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[n])))
    }
    let samples = read(SampleFile.self, 2).samples, old = read(PoseModel.self, 3)
    let new = Trainer.train(old, base: samples, steps: 14000, rate: 0.001)
    for k in [1, 0.65, 0.5] as [Float] {
        let set = samples.map { s in Sample(name: s.name, pose: s.pose, q: Trainer.towardCamera(s.q, k)) }
        print("пальцы короче до \(k): было \(Trainer.accuracy(old, set)), стало \(Trainer.accuracy(new, set))")
    }
    save(new, CommandLine.arguments[3])
    exit(0)
}

let poseOf: [String: Pose] = [
    "one": .point, "mute": .point,
    "peace": .two, "peace_inverted": .two, "two_up": .two, "two_up_inverted": .two, "three2": .two,
    "three": .three, "ok": .pinch, "rock": .horns,
    "palm": .palm, "stop": .palm, "stop_inverted": .palm, "four": .palm,
    "fist": .fist, "like": .thumb, "dislike": .thumb, "call": .call,
]

var best: [String: (y: Double, sample: Sample)] = [:]
for line in try! String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8).split(separator: "\n") {
    let c = line.split(separator: " ").map(String.init), v = c[4...].map { Double($0)! }
    let sure = (0..<21).map { v[$0 * 3 + 2] }
    guard sure.min()! > 0.03, sure.filter({ $0 > 0.3 }).count >= 17 else { continue }
    let points = (0..<21).map { CGPoint(x: v[$0 * 3], y: v[$0 * 3 + 1]) }
    // На фото бывает и вторая, опущенная рука; жест показывает верхняя.
    let y = points.map(\.y).reduce(0, +) / 21, key = c[1] + c[2]
    if y < best[key]?.y ?? .infinity { best[key] = (y, Sample(name: c[0], pose: poseOf[c[0]]!, q: canonical(points))) }
}
// Каждое десятое фото обучающей части тоже откладываем: в h/ нет «рожек», большого пальца и «звонка».
func held(_ key: String) -> Bool { key.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % 10 == 0 }
func file(_ key: String) -> String { String(key.dropLast()) }
let test = best.filter { $0.key.hasSuffix("0") && ($0.key.hasPrefix("h/") || held(file($0.key))) }.map(\.value.sample)
let real = best.filter { !$0.key.hasPrefix("h/") && !held(file($0.key)) }.sorted { $0.key < $1.key }.map(\.value.sample)
print("обучение", real.count, "проверка", test.count)

// Берёт пальцы fingers (0 — большой … 4 — мизинец) у одной руки, остальные у другой.
func mix(_ a: Canonical, _ fingers: [Int], from b: Canonical) -> Canonical {
    var r = a
    for f in fingers { for j in 1 + f * 4...4 + f * 4 { r[j] = b[j] } }
    return r
}

// В наборе щипок только с прямыми пальцами («ок»), а у курсора большой палец всегда прижат.
// Собираем недостающее из разных рук, а «ничего» — из сочетаний, которых среди жестов нет.
func synthetic(_ s: [Sample], _ n: Int) -> [Sample] {
    func pool(_ names: String...) -> [Canonical] { s.filter { names.contains($0.name) }.map(\.q) }
    let ok = pool("ok"), one = pool("one", "mute"), open = pool("palm", "stop", "like", "call", "three2")
    let fist = pool("fist"), two = pool("peace", "two_up", "peace_inverted"), three = pool("three"), palm = pool("palm", "stop", "four")
    return (0..<n).flatMap { _ -> [Sample] in
        let curled = Bool.random() ? one.randomElement()! : fist.randomElement()!
        return [
            Sample(name: "щипок с кулаком", pose: .pinch, q: mix(ok.randomElement()!, [2, 3, 4], from: curled)),
            Sample(name: "указ. и большой", pose: .point, q: mix(one.randomElement()!, [0], from: open.randomElement()!)),
            Sample(name: "два и большой", pose: .two, q: mix(two.randomElement()!, [0], from: open.randomElement()!)),
            Sample(name: "три и большой", pose: .three, q: mix(three.randomElement()!, [0], from: open.randomElement()!)),
            Sample(name: "ничего", pose: .none, q: mix(fist.randomElement()!, [[2], [3], [2, 3], [3, 4], [4], [2, 4]].randomElement()!, from: palm.randomElement()!)),
        ]
    }
}

let train = real + synthetic(real, 500)
var model = Trainer.train(Trainer.fresh(), base: train, steps: 14000, rate: 0.002)

func report(_ title: String, _ samples: [Sample]) {
    print(title)
    for (name, group) in Dictionary(grouping: samples, by: \.name).sorted(by: { $0.key < $1.key }) {
        let wrong = Dictionary(grouping: group.map { model.best(features($0.q)) }.filter { $0 != group[0].pose }, by: { $0 }).mapValues(\.count)
        print("  \(name) \(group.count - wrong.values.reduce(0, +))/\(group.count)", wrong.map { "\($0.key):\($0.value)" }.joined(separator: " "))
    }
    print(String(format: "  итого %.1f%%", Trainer.accuracy(model, samples) * 100))
}
report("Фото, которых сеть не видела", test)
report("Составные позы из тех же фото", synthetic(test, 60))
save(model, CommandLine.arguments[2])
let kept = Dictionary(grouping: train, by: \.pose).sorted { $0.key.rawValue < $1.key.rawValue }.flatMap { $0.value.shuffled().prefix(160) }
try! JSONEncoder().encode(SampleFile(kept)).write(to: URL(fileURLWithPath: CommandLine.arguments[3]))
