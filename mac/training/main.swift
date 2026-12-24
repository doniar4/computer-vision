import Foundation

// Обучение PoseModel.json. Вход — текст: «класс файл проход номер_руки 21×(x y уверенность)».
// Сборка: swiftc -Ounchecked main.swift ../PoseModel.swift -o train && ./train точки.txt ../PoseModel.json
// Файлы из папки h/ в обучении не участвуют: на них считается точность.
let poseOf: [String: Pose] = [
    "one": .point, "mute": .point,
    "peace": .two, "peace_inverted": .two, "two_up": .two, "two_up_inverted": .two, "three2": .two,
    "three": .three, "ok": .pinch, "rock": .horns,
    "palm": .palm, "stop": .palm, "stop_inverted": .palm, "four": .palm,
    "fist": .fist, "call": .none, "like": .none, "dislike": .none,
]

struct Sample { var name: String, pose: Pose, q: [SIMD2<Float>] }
var best: [String: (y: Double, sample: Sample)] = [:]
var skipped = 0
for line in try! String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8).split(separator: "\n") {
    let c = line.split(separator: " ").map(String.init)
    let v = c[4...].map { Double($0)! }
    let points = (0..<21).map { CGPoint(x: v[$0 * 3], y: v[$0 * 3 + 1]) }
    let sure = (0..<21).map { v[$0 * 3 + 2] }
    guard isReliable(sure) else { skipped += 1; continue }
    // На фото бывает и вторая, опущенная рука; жест показывает верхняя.
    let y = points.map(\.y).reduce(0, +) / 21, key = c[1] + c[2]
    if y < best[key]?.y ?? .infinity { best[key] = (y, Sample(name: c[0], pose: poseOf[c[0]]!, q: canonical(points))) }
}
func isReliable(_ sure: [Double]) -> Bool { sure.min()! > 0.03 && sure.filter { $0 > 0.3 }.count >= 17 }

let test = best.filter { $0.key.hasPrefix("h/") && $0.key.hasSuffix("0") }.map(\.value.sample)
let real = best.filter { !$0.key.hasPrefix("h/") }.sorted { $0.key < $1.key }.map(\.value.sample)
print("обучение", real.count, "проверка", test.count, "пропущено рук", skipped)

var rng = SystemRandomNumberGenerator()
func noise(_ s: Float) -> Float {
    let u = Float.random(in: 1e-6...1, using: &rng), v = Float.random(in: 0...1, using: &rng)
    return s * (-2 * log(u)).squareRoot() * cos(2 * .pi * v)
}
// Берёт пальцы fingers (0 — большой … 4 — мизинец) у одной руки, остальные у другой.
func mix(_ a: [SIMD2<Float>], _ fingers: [Int], from b: [SIMD2<Float>]) -> [SIMD2<Float>] {
    var r = a
    for f in fingers { for j in 1 + f * 4...4 + f * 4 { r[j] = b[j] } }
    return r
}
func pool(_ s: [Sample], _ names: String...) -> [[SIMD2<Float>]] { s.filter { names.contains($0.name) }.map(\.q) }

// В наборе щипок только с прямыми пальцами («ок»), а у курсора большой палец всегда прижат.
// Собираем недостающее из разных рук: щипок с поджатыми пальцами и «указательный + свободный большой».
func synthetic(_ s: [Sample], _ n: Int) -> [Sample] {
    let ok = pool(s, "ok"), one = pool(s, "one", "mute"), open = pool(s, "palm", "stop", "like", "call", "three2")
    let fist = pool(s, "fist"), two = pool(s, "peace", "two_up", "peace_inverted"), three = pool(s, "three")
    return (0..<n).flatMap { _ -> [Sample] in
        let curled = Bool.random() ? one.randomElement()! : fist.randomElement()!
        return [
            Sample(name: "щипок с кулаком", pose: .pinch, q: mix(ok.randomElement()!, [2, 3, 4], from: curled)),
            Sample(name: "указ. и большой", pose: .point, q: mix(one.randomElement()!, [0], from: open.randomElement()!)),
            Sample(name: "два и большой", pose: .two, q: mix(two.randomElement()!, [0], from: open.randomElement()!)),
            Sample(name: "три и большой", pose: .three, q: mix(three.randomElement()!, [0], from: open.randomElement()!)),
        ]
    }
}

func augment(_ q: [SIMD2<Float>]) -> [Float] {
    let turn = noise(0.12), sx = Float.random(in: 0.75...1.15), sy = Float.random(in: 0.75...1.15)
    let hand = q.map { p -> CGPoint in
        let x = p.x * sx, y = p.y * sy
        return CGPoint(x: Double(x * cos(turn) - y * sin(turn) + noise(0.025)), y: Double(x * sin(turn) + y * cos(turn) + noise(0.025)))
    }
    return features(canonical(hand))
}

let sizes = [features(real[0].q).count, 64, 32, Pose.allCases.count]
var model = PoseModel(layers: (0..<3).map { n in
    let (i, o) = (sizes[n], sizes[n + 1]), s = (2 / Float(i)).squareRoot()
    return Layer(inputs: i, outputs: o, weights: (0..<i * o).map { _ in noise(s) }, bias: .init(repeating: 0, count: o))
})

// Обычный Adam по мини-пакетам. Классы выравниваем, чтобы частые не задавили редкие.
let train = real + synthetic(real, 500)
let groups = Dictionary(grouping: train, by: \.pose)
var m = model.layers.map { [Float](repeating: 0, count: $0.weights.count + $0.outputs) }
var v = m, g = m
let steps = 9000, batch = 48
for step in 1...steps {
    for l in g.indices { for k in g[l].indices { g[l][k] = 0 } }
    for b in 0..<batch {
        let s = groups[Pose(rawValue: b % Pose.allCases.count)!]!.randomElement(using: &rng)!
        var acts = [augment(s.q)]
        for (n, l) in model.layers.enumerated() {
            var out = l.bias
            let a = acts[n]
            for o in 0..<l.outputs {
                var sum = out[o]
                for i in 0..<l.inputs { sum += l.weights[o * l.inputs + i] * a[i] }
                out[o] = n < 2 ? max(0, sum) : sum
            }
            acts.append(out)
        }
        let top = acts[3].max()!, e = acts[3].map { exp($0 - top) }, sum = e.reduce(0, +)
        var delta = e.map { $0 / sum }
        for k in delta.indices { delta[k] -= (k == s.pose.rawValue ? 0.93 : 0) + 0.01 * (k == s.pose.rawValue ? 0 : 1) }
        for n in (0..<3).reversed() {
            let l = model.layers[n], a = acts[n]
            var back = [Float](repeating: 0, count: l.inputs)
            for o in 0..<l.outputs where delta[o] != 0 {
                for i in 0..<l.inputs {
                    g[n][o * l.inputs + i] += delta[o] * a[i]
                    back[i] += delta[o] * l.weights[o * l.inputs + i]
                }
                g[n][l.weights.count + o] += delta[o]
            }
            if n > 0 { for i in back.indices where a[i] <= 0 { back[i] = 0 } }
            delta = back
        }
    }
    let rate = 0.002 * (1 + cos(Float.pi * Float(step) / Float(steps))) / 2
    let c1 = 1 - pow(0.9, Float(step)), c2 = 1 - pow(0.999, Float(step))
    for n in 0..<3 {
        let count = model.layers[n].weights.count
        for k in g[n].indices {
            let grad = g[n][k] / Float(batch)
            m[n][k] = 0.9 * m[n][k] + 0.1 * grad
            v[n][k] = 0.999 * v[n][k] + 0.001 * grad * grad
            let change = rate * (m[n][k] / c1) / ((v[n][k] / c2).squareRoot() + 1e-8)
            if k < count { model.layers[n].weights[k] -= change + rate * 0.003 * model.layers[n].weights[k] }
            else { model.layers[n].bias[k - count] -= change }
        }
    }
}

func report(_ title: String, _ samples: [Sample]) {
    print(title)
    var right = 0, sure = 0, sureWrong = 0
    for (name, group) in Dictionary(grouping: samples, by: \.name).sorted(by: { $0.key < $1.key }) {
        var wrong: [Pose: Int] = [:]
        for s in group {
            let p = model.predict(features(s.q)), k = p.indices.max { p[$0] < p[$1] }!
            if p[k] > 0.6 { sure += 1; if k != s.pose.rawValue { sureWrong += 1 } }
            if k == s.pose.rawValue { right += 1 } else { wrong[Pose(rawValue: k)!, default: 0] += 1 }
        }
        let ok = group.count - wrong.values.reduce(0, +)
        print("  \(name) \(ok)/\(group.count)", wrong.isEmpty ? "" : wrong.map { "\($0.key):\($0.value)" }.joined(separator: " "))
    }
    print("  итого \(right * 1000 / samples.count)‰; уверенных ответов \(sure), из них ошибочных \(sureWrong)")
}
report("Проверка на фото, которых сеть не видела", test)
report("Составные позы из тех же фото", synthetic(test, 60))
for n in model.layers.indices {
    model.layers[n].weights = model.layers[n].weights.map { ($0 * 10000).rounded() / 10000 }
    model.layers[n].bias = model.layers[n].bias.map { ($0 * 10000).rounded() / 10000 }
}
try! JSONEncoder().encode(model).write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
