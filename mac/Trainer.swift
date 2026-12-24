import CoreGraphics
import Foundation

typealias Canonical = [SIMD2<Float>]

struct Sample {
    var name: String // откуда пример: класс набора или «я»
    var pose: Pose
    var q: Canonical
}

// Готовые примеры, которые едут вместе с программой: без них сеть, доученная на одной руке, забыла бы остальное.
struct SampleFile: Codable {
    var poses: [Int]
    var points: [[Float]]

    init(_ samples: [Sample]) {
        poses = samples.map(\.pose.rawValue)
        points = samples.map { $0.q.flatMap { [($0.x * 100).rounded() / 100, ($0.y * 100).rounded() / 100] } }
    }

    var samples: [Sample] {
        zip(poses, points).map { pose, v in
            Sample(name: "набор", pose: Pose(rawValue: pose)!, q: (0..<21).map { SIMD2(v[$0 * 2], v[$0 * 2 + 1]) })
        }
    }
}

enum Trainer {
    static func noise(_ s: Float) -> Float {
        let u = Float.random(in: 1e-6...1), v = Float.random(in: 0...1)
        return s * (-2 * log(u)).squareRoot() * cos(2 * .pi * v)
    }

    // Пальцы направлены к камере: на картинке они короче, а ладонь прежняя. На фото набора такого почти нет,
    // а перед экраном так держат руку постоянно.
    static func towardCamera(_ q: Canonical, _ length: Float, spread: Float = 0) -> Canonical {
        var r = q
        for root in [5, 9, 13, 17] {
            let k = min(1, length * Float.random(in: 1 - spread...1 + spread))
            for j in root + 1...root + 3 { r[j] = q[root] + (q[j] - q[root]) * k }
        }
        return r
    }

    // У щипка большой и указательный должны сойтись, поэтому меняем только остальные пальцы и все сразу.
    private static func swapFingers(_ a: Canonical, _ b: Canonical, _ pose: Pose) -> Canonical {
        var r = a
        let fingers = pose == .pinch ? [2, 3, 4] : (0..<5).filter { _ in Bool.random() }
        for f in fingers { for j in 1 + f * 4...4 + f * 4 { r[j] = b[j] } }
        return r
    }

    // Чуть поворачивает, растягивает и дрожит точками: сеть не должна зависеть от таких мелочей.
    static func augment(_ source: Canonical) -> [Float] {
        let q = Bool.random() ? source : towardCamera(source, .random(in: 0.45...1), spread: 0.15)
        let turn = noise(0.12), sx = Float.random(in: 0.75...1.15), sy = Float.random(in: 0.75...1.15)
        return features(canonical(q.map { p in
            let x = p.x * sx, y = p.y * sy
            return CGPoint(x: Double(x * cos(turn) - y * sin(turn) + noise(0.025)), y: Double(x * sin(turn) + y * cos(turn) + noise(0.025)))
        }))
    }

    static func fresh() -> PoseModel {
        let sizes = [features([SIMD2<Float>](repeating: .zero, count: 21)).count, 64, 32, Pose.learned.count]
        return PoseModel(layers: (0..<3).map { n in
            let (i, o) = (sizes[n], sizes[n + 1]), s = (2 / Float(i)).squareRoot()
            return Layer(inputs: i, outputs: o, weights: (0..<i * o).map { _ in noise(s) }, bias: .init(repeating: 0, count: o))
        })
    }

    static func accuracy(_ model: PoseModel, _ samples: [Sample]) -> Double {
        let right = samples.filter { model.best(features($0.q)) == $0.pose }.count
        return Double(right) / Double(max(samples.count, 1))
    }

    // Adam по мини-пакетам. Позы чередуются поровну; own — примеры хозяина, им достаётся половина.
    static func train(_ start: PoseModel, base: [Sample], own: [Sample] = [], steps: Int, rate top: Float) -> PoseModel {
        var model = start
        let groups = Dictionary(grouping: base, by: \.pose), mine = Dictionary(grouping: own, by: \.pose)
        let poses = Pose.learned.filter { groups[$0] != nil }
        var m = model.layers.map { [Float](repeating: 0, count: $0.weights.count + $0.outputs) }
        var v = m, g = m
        let batch = 48, count = Pose.learned.count
        for step in 1...steps {
            for l in g.indices { for k in g[l].indices { g[l][k] = 0 } }
            for b in 0..<batch {
                let pose = poses[(b + step) % poses.count]
                let s = (b % 2 == 0 ? mine[pose]?.randomElement() : nil) ?? groups[pose]!.randomElement()!
                var hand = s.q
                // Пальцы разных людей на одной ладони: жест тот же, а рука новая.
                if Float.random(in: 0...1) < 0.4 { hand = swapFingers(hand, groups[pose]!.randomElement()!.q, pose) }
                // Рука на полпути от одного жеста к другому: ответ тоже посередине, лишь бы не щипок.
                var second = pose, blend: Float = 0
                if pose != .pinch, Float.random(in: 0...1) < 0.2 {
                    second = poses.filter { $0 != .pinch }.randomElement()!
                    blend = .random(in: 0.2...0.8)
                    hand = zip(hand, groups[second]!.randomElement()!.q).map { $0 + ($1 - $0) * blend }
                }
                var acts = [augment(hand)]
                for (n, l) in model.layers.enumerated() {
                    var out = l.bias
                    let a = acts[n]
                    l.weights.withUnsafeBufferPointer { w in a.withUnsafeBufferPointer { a in
                        for o in 0..<l.outputs {
                            var sum = out[o]
                            for i in 0..<l.inputs { sum += w[o * l.inputs + i] * a[i] }
                            out[o] = n < 2 ? max(0, sum) : sum
                        }
                    } }
                    acts.append(out)
                }
                let peak = acts[3].max()!, e = acts[3].map { exp($0 - peak) }, sum = e.reduce(0, +)
                var delta = e.map { $0 / sum }
                for k in 0..<count {
                    let share = (k == pose.rawValue ? 1 - blend : 0) + (k == second.rawValue ? blend : 0)
                    delta[k] -= 0.01 + share * (1 - 0.01 * Float(count))
                }
                for n in (0..<3).reversed() {
                    let l = model.layers[n], a = acts[n], bias = l.weights.count
                    var back = [Float](repeating: 0, count: l.inputs)
                    g[n].withUnsafeMutableBufferPointer { g in l.weights.withUnsafeBufferPointer { w in
                        for o in 0..<l.outputs where delta[o] != 0 {
                            for i in 0..<l.inputs {
                                g[o * l.inputs + i] += delta[o] * a[i]
                                back[i] += delta[o] * w[o * l.inputs + i]
                            }
                            g[bias + o] += delta[o]
                        }
                    } }
                    if n > 0 { for i in back.indices where a[i] <= 0 { back[i] = 0 } }
                    delta = back
                }
            }
            let rate = top * (1 + cos(Float.pi * Float(step) / Float(steps))) / 2
            let c1 = 1 - pow(0.9, Float(step)), c2 = 1 - pow(0.999, Float(step))
            for n in 0..<3 {
                let weights = model.layers[n].weights.count
                for k in g[n].indices {
                    let grad = g[n][k] / Float(batch)
                    m[n][k] = 0.9 * m[n][k] + 0.1 * grad
                    v[n][k] = 0.999 * v[n][k] + 0.001 * grad * grad
                    let change = rate * (m[n][k] / c1) / ((v[n][k] / c2).squareRoot() + 1e-8)
                    if k < weights { model.layers[n].weights[k] -= change + rate * 0.003 * model.layers[n].weights[k] }
                    else { model.layers[n].bias[k - weights] -= change }
                }
            }
        }
        return model
    }
}

extension PoseModel {
    func best(_ input: [Float]) -> Pose {
        let p = predict(input)
        return Pose(rawValue: p.indices.max { p[$0] < p[$1] }!)!
    }
}
