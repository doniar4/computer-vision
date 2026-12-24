import AppKit

// Рисует иконку программы: щипок по 21 точке настоящей руки и кольцо пойманного нажатия.
// swiftc icon/main.swift PoseModel.swift Trainer.swift -o /tmp/icon && /tmp/icon PoseSamples.json AppIcon.icns
let samples = try! JSONDecoder().decode(SampleFile.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))).samples
let hand = samples[743].q

func picture(_ size: Int) -> Data {
    let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: Double(size) / 1024, y: Double(size) / 1024)
    c.addPath(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil))
    c.setFillColor(CGColor(srgbRed: 1, green: 0.78, blue: 0.24, alpha: 1))
    c.fillPath()
    let k = 330.0
    func p(_ i: Int) -> CGPoint { CGPoint(x: 560 + Double(hand[i].x) * k, y: 215 - Double(hand[i].y) * k) }
    let ink = CGColor(srgbRed: 0.13, green: 0.1, blue: 0, alpha: 1)
    c.setLineCap(.round)
    c.setLineJoin(.round)
    c.setFillColor(ink)
    c.setStrokeColor(ink)
    c.setLineWidth(0.26 * k)
    c.addLines(between: [0, 1, 5, 9, 13, 17].map(p))
    c.closePath()
    c.drawPath(using: .fillStroke)
    c.setLineWidth(0.21 * k)
    for f in 0..<5 {
        c.addLines(between: (1 + f * 4...4 + f * 4).map(p))
        c.strokePath()
    }
    let tip = CGPoint(x: (p(4).x + p(8).x) / 2, y: (p(4).y + p(8).y) / 2)
    c.setFillColor(CGColor(srgbRed: 0, green: 0.72, blue: 0.78, alpha: 1))
    c.fillEllipse(in: CGRect(x: tip.x - 46, y: tip.y - 46, width: 92, height: 92))
    return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
}

let set = FileManager.default.temporaryDirectory.appendingPathComponent("HandControl-\(getpid()).iconset")
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try! picture(size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try! picture(size * 2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", set.path, "-o", CommandLine.arguments[2]]
try! tool.run()
tool.waitUntilExit()
exit(tool.terminationStatus)
