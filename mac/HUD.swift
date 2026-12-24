import AppKit

// Символ внизу экрана: какой жест понят и сколько осталось до переключения стола.
final class HUD {
    private let panel: NSPanel
    private let icon = NSImageView()
    private let bar = CALayer()
    private var shown = ""
    private var hide: DispatchWorkItem?
    private let size = CGSize(width: 96, height: 96)

    init() {
        panel = NSPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let view = NSView(frame: CGRect(origin: .zero, size: size))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor(white: 0.1, alpha: 0.88).cgColor
        view.layer?.cornerRadius = 20
        view.layer?.masksToBounds = true
        icon.frame = CGRect(x: 20, y: 22, width: 56, height: 56)
        icon.contentTintColor = .white
        icon.symbolConfiguration = .init(pointSize: 34, weight: .medium)
        view.addSubview(icon)
        bar.backgroundColor = NSColor.systemTeal.cgColor
        view.layer?.addSublayer(bar)
        panel.contentView = view
    }

    // key — что показано; пока он тот же, символ не появляется заново. part — полоска заполнения.
    func show(_ symbol: String, key: String, part: Double? = nil) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bar.frame = CGRect(x: 0, y: 0, width: size.width * (part ?? 0), height: 8)
        CATransaction.commit()
        guard key != shown || part != nil else { return }
        if key != shown {
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            place(nearCursor: part != nil)
            shown = key
        }
        panel.orderFrontRegardless()
        hide?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.panel.orderOut(nil) }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    // Пока жест удерживают, смотрят на курсор: полоску показываем рядом с ним. Остальное — внизу экрана.
    private func place(nearCursor: Bool) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let area = screen?.visibleFrame else { return }
        var spot = CGPoint(x: area.midX - size.width / 2, y: area.minY + 40)
        if nearCursor {
            spot.x = mouse.x + 28 + size.width < area.maxX ? mouse.x + 28 : mouse.x - 28 - size.width
            spot.y = min(max(mouse.y - size.height / 2, area.minY), area.maxY - size.height)
        }
        panel.setFrameOrigin(spot)
    }

    func clear() {
        shown = ""
        panel.orderOut(nil)
    }
}

extension Pose {
    var symbol: String {
        switch self {
        case .none: return "questionmark"
        case .point: return "cursorarrow"
        case .two: return "arrow.up.and.down"
        case .three: return "rectangle.on.rectangle"
        case .pinch: return "cursorarrow.click"
        case .horns: return "contextualmenu.and.cursorarrow"
        case .palm: return "hand.raised.fill"
        case .fist: return "pause.fill"
        case .thumb: return "hand.thumbsup.fill"
        case .call: return "speaker.wave.2.fill"
        case .four: return "macwindow.on.rectangle"
        }
    }
}
