import CoreGraphics
import Foundation

// Маленькая нейросеть: 21 точка руки → поза. Обучена на фото людей из набора HaGRID (см. training/).
enum Pose: Int, CaseIterable {
    case none, point, two, three, pinch, horns, palm, fist, thumb, call
    case four // сеть её не знает: это ладонь с прижатым большим пальцем, см. foldedThumb

    static let learned = allCases.filter { $0 != .four }

    var title: String {
        switch self {
        case .none: return "—"
        case .point: return "Указательный: курсор"
        case .two: return "Два пальца: прокрутка"
        case .three: return "Три пальца: рабочие столы"
        case .pinch: return "Щипок: нажатие"
        case .horns: return "Указательный и мизинец: правый клик"
        case .palm: return "Ладонь: пауза"
        case .fist: return "Кулак: пауза"
        case .thumb: return "Большой палец: назад или вперёд"
        case .call: return "Большой и мизинец: громкость, рабочий стол"
        case .four: return "Четыре пальца: вкладки и окна"
        }
    }
}

// Приводит руку к единому виду: запястье в нуле, ладонь вверх и одного размера, левая рука как правая.
func canonical(_ hand: [CGPoint]) -> [SIMD2<Float>] {
    let p = hand.map { SIMD2(Float($0.x), Float($0.y)) - SIMD2(Float(hand[0].x), Float(hand[0].y)) }
    let knuckles = [5, 9, 13, 17]
    let up = knuckles.reduce(SIMD2<Float>.zero) { $0 + p[$1] } / 4
    let size = max(knuckles.reduce(Float(0)) { $0 + (p[$1] * p[$1]).sum().squareRoot() } / 4, 1e-4)
    let length = max((up * up).sum().squareRoot(), 1e-4)
    let y = -up / length, x = SIMD2(-y.y, y.x) // ось y вниз, как на экране
    var q = p.map { SIMD2(($0 * x).sum(), ($0 * y).sum()) / size }
    if q[5].x > q[17].x { q = q.map { SIMD2(-$0.x, $0.y) } }
    return q
}

// 1 — большой палец прижат поперёк ладони, 0 — отведён.
func foldedThumb(_ q: [SIMD2<Float>]) -> Float {
    let v = q[4] - q[17]
    return min(1, max(0, (0.75 - (v * v).sum().squareRoot()) / 0.25))
}

func features(_ q: [SIMD2<Float>]) -> [Float] {
    func d(_ a: Int, _ b: Int) -> Float { let v = q[a] - q[b]; return (v * v).sum().squareRoot() }
    var f = q.dropFirst().flatMap { [$0.x, $0.y] }
    f += [d(4, 8), d(4, 12), d(4, 16), d(8, 12), d(4, 6), d(3, 7)]
    f += [5, 9, 13, 17].map { d($0 + 3, 0) - d($0 + 1, 0) }
    return f
}

struct Layer: Codable {
    var inputs: Int, outputs: Int
    var weights: [Float], bias: [Float] // weights[o * inputs + i]
}

struct PoseModel: Codable {
    var layers: [Layer]

    // Обученная на вашей руке, если она есть, иначе исходная.
    static func load() -> PoseModel {
        let base = loadBase()
        guard let data = try? Data(contentsOf: personalURL),
              let model = try? JSONDecoder().decode(PoseModel.self, from: data),
              model.layers.map(\.inputs) == base.layers.map(\.inputs), model.layers.last?.outputs == base.layers.last?.outputs
        else { return base }
        return model
    }

    static let personalURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("HandControl/PoseModel.json")

    static func loadBase() -> PoseModel {
        guard let url = Bundle.main.url(forResource: "PoseModel", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let model = try? JSONDecoder().decode(PoseModel.self, from: data)
        else { fatalError("Нет PoseModel.json: соберите программу через build.sh") }
        return model
    }

    // Вероятность каждой позы.
    func predict(_ input: [Float]) -> [Float] {
        var a = input
        for (n, l) in layers.enumerated() {
            var out = l.bias
            for o in 0..<l.outputs {
                for i in 0..<l.inputs { out[o] += l.weights[o * l.inputs + i] * a[i] }
                if n < layers.count - 1 { out[o] = max(0, out[o]) }
            }
            a = out
        }
        let top = a.max() ?? 0
        let e = a.map { exp($0 - top) }, sum = e.reduce(0, +)
        return e.map { $0 / sum }
    }
}
