import CoreGraphics
import CoreVideo

// «Оптическая мышка»: сравнивает рисунок кожи ладони в соседних кадрах и находит сдвиг
// с точностью до долей пикселя. Точки руки дрожат в десятки раз сильнее.
struct PalmFlow {
    private static let side = 32 // точек сетки по стороне участка ладони
    private var previous: [Float] = []
    private var width = 0, height = 0

    // Запоминает яркость нового кадра. Возвращает функцию-измеритель сдвига между прошлым и новым.
    mutating func load(_ buffer: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard CVPixelBufferIsPlanar(buffer), let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return }
        load(base.assumingMemoryBound(to: UInt8.self), CVPixelBufferGetWidthOfPlane(buffer, 0),
             CVPixelBufferGetHeightOfPlane(buffer, 0), CVPixelBufferGetBytesPerRowOfPlane(buffer, 0))
    }

    private(set) var current: [Float] = []

    // Уменьшаем вдвое усреднением: меньше шума матрицы и вчетверо меньше работы.
    mutating func load(_ luma: UnsafePointer<UInt8>, _ w: Int, _ h: Int, _ stride: Int) {
        swap(&previous, &current)
        if width != w / 2 || height != h / 2 {
            (width, height) = (w / 2, h / 2)
            previous = []
            current = [Float](repeating: 0, count: width * height)
        }
        if current.count != width * height { current = [Float](repeating: 0, count: width * height) }
        let (cw, ch) = (width, height)
        current.withUnsafeMutableBufferPointer { out in
            for y in 0..<ch {
                let a = luma + y * 2 * stride, b = a + stride
                for x in 0..<cw {
                    let i = x * 2
                    out[y * cw + x] = Float(Int(a[i]) + Int(a[i + 1]) + Int(b[i]) + Int(b[i + 1])) / 4
                }
            }
        }
    }

    // from — где был участок в прошлом кадре, radius — его половина, guess — сдвиг по точкам руки.
    // Всё в пикселях исходного кадра. nil, если рисунок не сошёлся: смаз, поворот, рука перекрыта.
    func shift(from: CGPoint, radius: Double, guess: CGVector) -> CGVector? {
        guard previous.count == width * height, width > 0 else { return nil }
        let n = Self.side, step = Float(radius) / Float(n), half = Float(n - 1) / 2
        let (cx, cy) = (Float(from.x) / 2, Float(from.y) / 2)
        var (dx, dy) = (Float(guess.dx) / 2, Float(guess.dy) / 2)

        func sample(_ image: UnsafeBufferPointer<Float>, _ x: Float, _ y: Float) -> Float? {
            guard x >= 1, y >= 1, x < Float(width - 2), y < Float(height - 2) else { return nil }
            let (ix, iy) = (Int(x), Int(y)), (fx, fy) = (x - Float(ix), y - Float(iy)), i = iy * width + ix
            return (image[i] * (1 - fx) + image[i + 1] * fx) * (1 - fy) + (image[i + width] * (1 - fx) + image[i + width + 1] * fx) * fy
        }
        return previous.withUnsafeBufferPointer { old in current.withUnsafeBufferPointer { new in
            // Рисунок и его наклоны в прошлом кадре.
            var t = [Float](repeating: 0, count: n * n), gx = t, gy = t
            var (xx, xy, yy, mean) = (Float(0), Float(0), Float(0), Float(0))
            for j in 0..<n { for i in 0..<n {
                let x = cx + (Float(i) - half) * step, y = cy + (Float(j) - half) * step, k = j * n + i
                guard let v = sample(old, x, y), let l = sample(old, x - 1, y), let r = sample(old, x + 1, y),
                      let u = sample(old, x, y - 1), let d = sample(old, x, y + 1) else { return nil }
                t[k] = v; gx[k] = (r - l) / 2; gy[k] = (d - u) / 2
                xx += gx[k] * gx[k]; xy += gx[k] * gy[k]; yy += gy[k] * gy[k]; mean += v
            } }
            let count = Float(n * n), det = xx * yy - xy * xy
            mean /= count
            guard det > 1e-3 * (xx + yy) * (xx + yy), xx + yy > count * 0.3 else { return nil } // гладкое место

            var error = Float.infinity
            for _ in 0..<12 {
                var now = [Float](repeating: 0, count: n * n), nowMean = Float(0)
                for j in 0..<n { for i in 0..<n {
                    guard let v = sample(new, cx + (Float(i) - half) * step + dx, cy + (Float(j) - half) * step + dy) else { return nil }
                    now[j * n + i] = v; nowMean += v
                } }
                nowMean /= count
                var (bx, by, e) = (Float(0), Float(0), Float(0))
                for k in 0..<n * n {
                    let r = (t[k] - mean) - (now[k] - nowMean) // общая яркость могла измениться
                    bx += r * gx[k]; by += r * gy[k]; e += r * r
                }
                error = e / count
                let (mx, my) = ((yy * bx - xy * by) / det, (xx * by - xy * bx) / det)
                dx += mx; dy += my
                if mx * mx + my * my < 1e-5 { break }
            }
            var spread = Float(0)
            for v in t { spread += (v - mean) * (v - mean) }
            guard error < 0.35 * spread / count + 2 else { return nil }
            return CGVector(dx: Double(dx) * 2, dy: Double(dy) * 2)
        } }
    }
}
