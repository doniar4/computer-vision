import AppKit

// Кольцо вокруг курсора: появилось — щипок пойман, можно отпускать. Заполнилось — правый клик.
// Окно пропускает клики насквозь.
final class Ring {
    private let panel: NSPanel
    private let track = CAShapeLayer()
    private let fill = CAShapeLayer()
    private let size = 44.0
    private(set) var isShown = false

    init() {
        panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: size, height: size), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.hasShadow = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let view = NSView(frame: CGRect(x: 0, y: 0, width: size, height: size))
        view.wantsLayer = true
        // От верха по часовой стрелке.
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: size / 2, y: size / 2), radius: size / 2 - 5, startAngle: .pi / 2, endAngle: -1.5 * .pi, clockwise: true)
        for (layer, color, width) in [(track, NSColor(white: 1, alpha: 0.9), 3.0), (fill, NSColor.systemTeal, 5.0)] {
            layer.path = path
            layer.fillColor = nil
            layer.strokeColor = color.cgColor
            layer.lineWidth = width
            view.layer?.addSublayer(layer)
        }
        // Белое кольцо видно и на белом фоне: у него тёмная тень.
        track.shadowOpacity = 0.7
        track.shadowRadius = 2
        track.shadowOffset = .zero
        panel.contentView = view
    }

    func show(_ part: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.strokeEnd = part
        CATransaction.commit()
        guard !isShown else { return }
        isShown = true
        let mouse = NSEvent.mouseLocation
        panel.setFrameOrigin(CGPoint(x: mouse.x - size / 2, y: mouse.y - size / 2))
        panel.orderFrontRegardless()
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        panel.orderOut(nil)
    }
}
