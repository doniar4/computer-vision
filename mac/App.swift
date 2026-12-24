import AppKit
import AVFoundation
import Carbon.HIToolbox

private let help = """
Указательный палец — двигать курсор
Щипок большим и указательным — клик, два быстрых — двойной
Щипок и движение — перетаскивание, выделение
Щипок большим и средним — правый клик
Два пальца — прокрутка
Три пальца в сторону — рабочие столы
Три пальца вверх / вниз — Mission Control / окна программы
Щипок двумя руками, развести / свести — масштаб
Ладонь или кулак — пауза, можно переставить руку
"""

private let bones: [[Int]] = [
    [0, 1, 2, 3, 4], [0, 5, 6, 7, 8], [5, 9, 10, 11, 12],
    [9, 13, 14, 15, 16], [13, 17, 18, 19, 20], [0, 17],
]

// Видео с камеры и точки рук поверх него.
final class PreviewView: NSView {
    private let video: AVCaptureVideoPreviewLayer
    private let lines = CAShapeLayer()
    private let dots = CAShapeLayer()

    init(session: AVCaptureSession) {
        video = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        video.videoGravity = .resizeAspectFill
        lines.strokeColor = NSColor.white.cgColor
        lines.fillColor = nil
        lines.lineWidth = 1.5
        dots.fillColor = NSColor.systemTeal.cgColor
        [video, lines, dots].forEach { layer?.addSublayer($0) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        [video, lines, dots].forEach { $0.frame = bounds }
        mirror()
    }

    func mirror() {
        guard let connection = video.connection, connection.isVideoMirroringSupported else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = true
    }

    func show(_ hands: [Hand], aspect: Double) {
        let scale = max(bounds.height, bounds.width / aspect)
        let offset = CGPoint(x: (bounds.width - aspect * scale) / 2, y: (bounds.height - scale) / 2)
        let linePath = CGMutablePath(), dotPath = CGMutablePath()
        for hand in hands {
            let p = hand.map {
                CGPoint(x: offset.x + $0.x * scale, y: bounds.height - offset.y - $0.y * scale)
            }
            for bone in bones { linePath.addLines(between: bone.map { p[$0] }) }
            for (i, q) in p.enumerated() {
                let r = i > 0 && i % 4 == 0 ? 4.0 : 2.0
                dotPath.addEllipse(in: CGRect(x: q.x - r, y: q.y - r, width: r * 2, height: r * 2))
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lines.path = linePath
        dots.path = dotPath
        CATransaction.commit()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let camera = HandCamera()
    private let mouse = Mouse()
    private lazy var engine = GestureEngine(output: mouse)
    private lazy var preview = PreviewView(session: camera.session)
    private let status = NSTextField(labelWithString: "Запускаю камеру…")
    private let toggleButton = NSButton(title: "", target: nil, action: nil)
    private let slider = NSSlider(value: 1, minValue: 0.4, maxValue: 2.5, target: nil, action: nil)
    private var panel: NSPanel!
    private var statusItem: NSStatusItem!
    private var toggleItem: NSMenuItem!
    private var hotKey: EventHotKeyRef?
    private var waitTimer: Timer?
    private var activity: NSObjectProtocol?
    private var enabled = false // меняется и читается на главном потоке
    private var controlling = false // то же для потока камеры

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        buildPanel()
        registerHotKey()
        refresh()
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Жесты")
        AVCaptureDevice.requestAccess(for: .video) { granted in
            DispatchQueue.main.async { granted ? self.startCamera() : self.cameraDenied() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        camera.queue.sync { engine.reset() } // не оставляем кнопку мыши нажатой
    }

    private func startCamera() {
        camera.onFrame = { [weak self] hands, time, aspect in self?.handle(hands, time, aspect) }
        do {
            try camera.start()
            preview.mirror()
            status.stringValue = "Покажите руку"
        } catch {
            status.stringValue = error.localizedDescription
        }
    }

    private func cameraDenied() {
        status.stringValue = "Нет доступа к камере. Включите его в настройках и запустите программу снова."
        openSettings("Privacy_Camera")
    }

    // Поток камеры
    private func handle(_ hands: [Hand], _ time: Double, _ aspect: Double) {
        let text: String
        if controlling {
            engine.process(hands, at: time)
            text = engine.isZooming ? "Две руки: масштаб" : engine.primary?.pose.rawValue ?? "Покажите руку"
        } else {
            text = hands.first.map { classify($0, previous: .none).rawValue } ?? "Покажите руку"
        }
        DispatchQueue.main.async {
            self.preview.show(hands, aspect: aspect)
            if self.waitTimer == nil { self.status.stringValue = text }
        }
    }

    @objc private func toggle() {
        if enabled { setEnabled(false); return }
        if AXIsProcessTrusted() { setEnabled(true); return }
        guard waitTimer == nil else { return }
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        status.stringValue = "Включите HandControl в «Универсальном доступе», и управление заработает"
        waitTimer = .scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            if AXIsProcessTrusted() { self.setEnabled(true) }
        }
    }

    private func setEnabled(_ on: Bool) {
        waitTimer?.invalidate()
        waitTimer = nil
        enabled = on
        camera.queue.async {
            self.controlling = on
            self.engine.reset()
        }
        refresh()
    }

    private func refresh() {
        let title = enabled ? "Выключить управление" : "Включить управление"
        toggleButton.title = title
        toggleItem.title = title
        statusItem.button?.image = NSImage(systemSymbolName: enabled ? "hand.point.up.left.fill" : "hand.raised",
                                           accessibilityDescription: enabled ? "Жесты включены" : "Жесты выключены")
    }

    @objc private func sensitivityChanged() {
        let value = slider.doubleValue
        UserDefaults.standard.set(value, forKey: "sensitivity")
        camera.queue.async { self.engine.sensitivity = value }
    }

    @objc private func showPanel() { panel.orderFrontRegardless() }

    private func openSettings(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }

    private func buildMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        toggleItem = menu.addItem(withTitle: "", action: #selector(toggle), keyEquivalent: "g")
        toggleItem.keyEquivalentModifierMask = [.control, .option]
        menu.addItem(withTitle: "Показать окно", action: #selector(showPanel), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Завершить", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        for item in menu.items where item.action != #selector(NSApplication.terminate) { item.target = self }
        statusItem.menu = menu
    }

    private func buildPanel() {
        toggleButton.target = self
        toggleButton.action = #selector(toggle)
        toggleButton.bezelStyle = .rounded
        toggleButton.controlSize = .large

        slider.target = self
        slider.action = #selector(sensitivityChanged)
        if let saved = UserDefaults.standard.object(forKey: "sensitivity") as? Double { slider.doubleValue = saved }
        sensitivityChanged()
        slider.setAccessibilityLabel("Скорость курсора и прокрутки")

        status.font = .systemFont(ofSize: 14, weight: .semibold)
        status.lineBreakMode = .byWordWrapping
        status.maximumNumberOfLines = 3
        let hint = NSTextField(labelWithString: "⌃⌥G — включить или выключить из любой программы")
        let list = NSTextField(wrappingLabelWithString: help)
        for label in [hint, list] {
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
        }
        let speed = NSStackView(views: [NSTextField(labelWithString: "Скорость"), slider])

        let stack = NSStackView(views: [preview, status, toggleButton, hint, speed, list])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        for view in [preview, status, toggleButton, speed, list] as [NSView] {
            view.widthAnchor.constraint(equalToConstant: 336).isActive = true
        }
        preview.heightAnchor.constraint(equalToConstant: 189).isActive = true

        panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .nonactivatingPanel, .utilityWindow],
                        backing: .buffered, defer: false)
        panel.title = "Управление жестами"
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = stack
        panel.setContentSize(stack.fittingSize)
        if let area = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(CGPoint(x: area.maxX - panel.frame.width - 16, y: area.maxY - 16))
        }
        panel.orderFrontRegardless()
    }

    // ⌃⌥G работает из любой программы и не требует разрешений.
    private func registerHotKey() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, data in
            Unmanaged<AppDelegate>.fromOpaque(data!).takeUnretainedValue().toggle()
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), nil)
        RegisterEventHotKey(UInt32(kVK_ANSI_G), UInt32(controlKey | optionKey),
                            EventHotKeyID(signature: 0x48414E44, id: 1), GetApplicationEventTarget(), 0, &hotKey)
    }
}
