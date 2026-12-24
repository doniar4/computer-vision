import AppKit
import AVFoundation
import Carbon.HIToolbox
import ServiceManagement

private let bones: [[Int]] = [
    [0, 1, 2, 3, 4], [0, 5, 6, 7, 8], [5, 9, 10, 11, 12],
    [9, 13, 14, 15, 16], [13, 17, 18, 19, 20], [0, 17],
]

// Видео с камеры и точки рук поверх него.
final class PreviewView: NSView {
    private let video: AVCaptureVideoPreviewLayer
    private let lines = CAShapeLayer()
    private let dots = CAShapeLayer()
    private let zoomed = CALayer() // видео и точки вместе: их приближаем к руке
    private var focus = CGRect(x: 0, y: 0, width: 1, height: 1)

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
        layer?.addSublayer(zoomed)
        [video, lines, dots].forEach { zoomed.addSublayer($0) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        zoomed.setAffineTransform(.identity)
        zoomed.frame = bounds
        [video, lines, dots].forEach { $0.frame = bounds }
        CATransaction.commit()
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
        var box = CGRect.null
        for hand in hands {
            let p = hand.points.map {
                CGPoint(x: offset.x + $0.x * scale, y: bounds.height - offset.y - $0.y * scale)
            }
            box = p.reduce(box) { $0.union(CGRect(origin: $1, size: .zero)) }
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
        follow(box)
        CATransaction.commit()
    }

    // Плавно наводит кадр на руку, а без руки возвращается к общему плану.
    private func follow(_ box: CGRect) {
        var goal = bounds
        if !box.isNull {
            let part = min(1, max(0.4, max(box.width / bounds.width, box.height / bounds.height) * 1.9))
            let size = CGSize(width: bounds.width * part, height: bounds.height * part)
            goal = CGRect(x: min(max(box.midX - size.width / 2, 0), bounds.width - size.width),
                          y: min(max(box.midY - size.height / 2, 0), bounds.height - size.height),
                          width: size.width, height: size.height)
        }
        if focus.width <= 1 { focus = bounds }
        let k = 0.15
        focus = CGRect(x: focus.minX + (goal.minX - focus.minX) * k, y: focus.minY + (goal.minY - focus.minY) * k,
                       width: focus.width + (goal.width - focus.width) * k,
                       height: focus.height + (goal.height - focus.height) * k)
        let scale = bounds.width / focus.width
        // Слой масштабируется вокруг своего центра, отсюда смещение от середины.
        zoomed.setAffineTransform(CGAffineTransform(translationX: (bounds.midX - focus.midX) * scale,
                                                    y: (bounds.midY - focus.midY) * scale).scaledBy(x: scale, y: scale))
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let lessonTitle = "Обучить на моей руке (1 минута)"
    private static let idleText = "Выключено. Нажмите ⌃⌥X"
    private let camera = HandCamera()
    private let mouse = Mouse()
    private lazy var journal = Journal(next: mouse) // только на потоке камеры
    private lazy var engine = GestureEngine(model: PoseModel.load(), output: journal) // только на потоке камеры
    private var lesson: Lesson? // только на потоке камеры
    private var lastHand = 0.0 // то же: когда последний раз видели руку
    private static let idleLimit = 600.0 // секунд без рук, после которых выключаемся сами
    private let hud = HUD()
    private let ring = Ring()
    private let list = GestureList(width: 336)
    private lazy var preview = PreviewView(session: camera.session)
    private let status = NSTextField(labelWithString: AppDelegate.idleText)
    private let toggleButton = NSButton(title: "", target: nil, action: nil)
    private let lessonButton = NSButton(title: AppDelegate.lessonTitle, target: nil, action: nil)
    private var forgetItem: NSMenuItem!
    private var busy = false // идёт урок: строку состояния занимает он
    private var panel: NSPanel!
    private var statusItem: NSStatusItem!
    private var toggleItem: NSMenuItem!
    private var hotKey: EventHotKeyRef?
    private var waitTimer: Timer?
    private var loginItem: NSMenuItem!
    private var journalItem: NSMenuItem!
    private static let journalKey = "journalOff"
    private var activity: NSObjectProtocol?
    private var enabled = false // меняется и читается на главном потоке
    private var controlling = false // то же для потока камеры

    // Из образа или прямо из «Загрузок» macOS запускает временную копию: разрешения и автозапуск у неё пропадут.
    static func isTemporaryCopy(_ path: String) -> Bool { path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/") }

    private func askToInstall() {
        let alert = NSAlert()
        alert.messageText = "Перенесите HandControl в «Программы»"
        alert.informativeText = "Сейчас открыта временная копия, macOS не запомнит её разрешения. Перетащите HandControl в папку «Программы» и откройте оттуда."
        alert.addButton(withTitle: "Открыть «Программы»")
        alert.addButton(withTitle: "Закрыть")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications")) }
        NSApp.terminate(nil)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Self.isTemporaryCopy(Bundle.main.bundlePath) { askToInstall(); return }
        buildMenu()
        buildPanel()
        let write = !UserDefaults.standard.bool(forKey: Self.journalKey)
        camera.queue.async { self.journal.isOn = write }
        registerHotKey()
        refresh()
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Жесты")
        camera.onFrame = { [weak self] hands, flow, time, aspect in self?.handle(hands, flow, time, aspect) }
        // Экран погас, заблокирован или Mac засыпает: камера не должна работать впустую.
        let off: (Notification) -> Void = { [weak self] _ in if self?.enabled == true { self?.setEnabled(false) } }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main, using: off)
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main, using: off)
        // При автозапуске ждём молча, окно не нужно.
        if SMAppService.mainApp.status != .enabled || !AXIsProcessTrusted() { showPanel() }
    }

    // Программу открыли ещё раз из Finder: показываем окно.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showPanel()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        camera.queue.sync {
            engine.reset()
            journal.flush()
        }
        mouse.flush() // не оставляем кнопку мыши нажатой
    }

    // Камера работает, только пока включено управление или идёт урок.
    private func startCamera(then action: @escaping () -> Void) {
        AVCaptureDevice.requestAccess(for: .video) { granted in
            DispatchQueue.main.async {
                guard granted else { self.cameraDenied(); return }
                do {
                    try self.camera.start()
                    self.preview.mirror()
                    self.status.stringValue = "Покажите руку"
                    action()
                } catch {
                    self.status.stringValue = error.localizedDescription
                    self.showPanel()
                }
            }
        }
    }

    private func cameraDenied() {
        endLesson()
        status.stringValue = "Нет доступа к камере. Включите его в настройках и запустите программу снова."
        showPanel()
        openSettings("Privacy_Camera")
    }

    // Поток камеры
    private func handle(_ hands: [Hand], _ flow: Flow, _ time: Double, _ aspect: Double) {
        if let lesson { teach(lesson, hands, time, aspect); return }
        var text = "Покажите руку"
        var shown: Pose?
        var pinchPart: Double?
        var mark: (symbol: String, key: String, part: Double?)?
        if controlling {
            // Пока печатают, руки мелькают перед камерой: жесты не слушаем.
            if mouse.isTyping {
                engine.reset()
                DispatchQueue.main.async {
                    self.ring.hide()
                    self.preview.show(hands, aspect: aspect)
                }
                return
            }
            if !hands.isEmpty || lastHand == 0 { lastHand = time }
            if time - lastHand > Self.idleLimit {
                lastHand = 0
                DispatchQueue.main.async { if self.enabled { self.setEnabled(false) } }
                return
            }
            withoutActuallyEscaping(flow) { engine.process(hands, aspect: aspect, flow: $0, at: time) }
            journal.frame(engine.primary, at: time)
            shown = engine.primary?.pose
            pinchPart = engine.pinchPart
            if engine.isZooming {
                text = "Две руки: масштаб"
                mark = ("plus.magnifyingglass", "zoom", nil)
            } else if let progress = engine.progress {
                text = engine.primary?.pose.title ?? ""
                mark = (progress.symbol, progress.symbol, progress.part)
            } else if let pose = engine.primary?.pose {
                text = engine.isPushing ? "Рука у края: еду дальше" : pose.title
                if pose != .none { mark = (pose.symbol, pose.symbol, nil) }
            }
        } else if let hand = hands.first {
            text = engine.model.best(features(canonical(hand.points))).title
        }
        DispatchQueue.main.async {
            if self.enabled, let pinchPart { self.ring.show(pinchPart) } else { self.ring.hide() }
            if self.enabled, let mark { self.hud.show(mark.symbol, key: mark.key, part: mark.part) }
            guard self.enabled || self.busy else { return } // последний кадр после выключения
            self.list.highlight(shown)
            if self.panel.isVisible { self.preview.show(hands, aspect: aspect) }
            if self.enabled { self.status.stringValue = text }
        }
    }

    // MARK: Урок

    @objc private func startLesson() {
        if busy { cancelLesson(); return }
        setEnabled(false)
        busy = true
        lessonButton.title = "Прервать обучение"
        toggleButton.isEnabled = false
        showPanel()
        startCamera { self.camera.queue.async { self.lesson = Lesson() } }
    }

    // Прервать можно, пока идёт запись. Само обучение длится пару секунд, его не трогаем.
    private func cancelLesson() {
        camera.queue.async {
            guard self.lesson != nil else { return }
            self.lesson = nil
            self.camera.stop()
            DispatchQueue.main.async {
                self.hud.clear()
                self.endLesson()
                self.preview.show([], aspect: 4.0 / 3)
            }
        }
    }

    private func endLesson() {
        busy = false
        lessonButton.title = Self.lessonTitle
        lessonButton.isEnabled = true
        toggleButton.isEnabled = true
        if !enabled { status.stringValue = Self.idleText }
    }

    // Поток камеры
    private func teach(_ lesson: Lesson, _ hands: [Hand], _ time: Double, _ aspect: Double) {
        let event = lesson.feed(hands, at: time)
        DispatchQueue.main.async {
            self.preview.show(hands, aspect: aspect)
            if case .show(let text, let symbol, let part) = event {
                self.status.stringValue = text
                self.hud.show(symbol, key: symbol, part: part)
            }
        }
        guard case .finished = event else { return }
        self.lesson = nil
        camera.stop()
        DispatchQueue.main.async {
            self.hud.clear()
            self.lessonButton.isEnabled = false
            self.preview.show([], aspect: aspect)
            self.status.stringValue = "Учусь на вашей руке, это несколько секунд…"
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let text: String
            do {
                let (model, report) = try Lesson.learn(lesson.samples, base: Lesson.baseSamples())
                self.camera.queue.async { self.engine.model = model }
                let numbers = "было \(Int(report.before * 100))%, стало \(Int(report.after * 100))%"
                text = report.kept ? "Готово: на вашей руке \(numbers)" : "Оставил прежнюю модель, она не хуже (\(numbers))"
            } catch {
                text = "Не получилось обучить: \(error.localizedDescription)"
            }
            DispatchQueue.main.async {
                self.status.stringValue = text
                self.toggleButton.isEnabled = true
                self.refresh()
                // Даём прочитать итог, потом строка снова показывает жесты.
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) { self.endLesson() }
            }
        }
    }

    @objc private func forgetLesson() {
        try? FileManager.default.removeItem(at: PoseModel.personalURL)
        camera.queue.async { self.engine.model = PoseModel.loadBase() }
        refresh()
    }

    // MARK: Управление

    @objc private func toggle() {
        if busy, !toggleButton.isEnabled { cancelLesson(); return } // ⌃⌥X во время урока прерывает его
        if enabled { setEnabled(false); return }
        if AXIsProcessTrusted() { setEnabled(true); return }
        // Доступ, выданный программе с другой подписью, мешает macOS показать запрос: убираем его.
        // Подпись не менялась — ничего не трогаем, иначе стёрли бы действующее разрешение.
        let signature = Self.signature(), key = "accessibilitySignature"
        if signature != UserDefaults.standard.string(forKey: key) {
            UserDefaults.standard.set(signature, forKey: key)
            let reset = Process()
            reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            reset.arguments = ["reset", "Accessibility", Bundle.main.bundleIdentifier!]
            try? reset.run()
            reset.waitUntilExit()
        }
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        openSettings("Privacy_Accessibility")
        showPanel()
        status.stringValue = "Настройки → Конфиденциальность и безопасность → Универсальный доступ: включите HandControl"
        waitTimer?.invalidate()
        waitTimer = .scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            if AXIsProcessTrusted() { self.setEnabled(true) }
        }
    }

    // По этому требованию macOS решает, та же это программа или другая.
    private static func signature() -> String {
        var code: SecCode?, file: SecStaticCode?, requirement: SecRequirement?, text: CFString?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &file) == errSecSuccess, let file,
              SecCodeCopyDesignatedRequirement(file, [], &requirement) == errSecSuccess, let requirement,
              SecRequirementCopyString(requirement, [], &text) == errSecSuccess, let text else { return "" }
        return text as String
    }

    // MARK: Журнал

    @objc private func toggleJournal() {
        let off = !UserDefaults.standard.bool(forKey: Self.journalKey)
        UserDefaults.standard.set(off, forKey: Self.journalKey)
        camera.queue.async {
            self.journal.flush()
            self.journal.isOn = !off
        }
        refresh()
    }

    @objc private func showJournal() {
        camera.queue.async {
            self.journal.flush()
            let text = JournalReport(Journal.read()).text
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = "Журнал жестов"
                alert.informativeText = text + "\n\nХранится только на этом Mac. Видео в нём нет."
                alert.addButton(withTitle: "Закрыть")
                alert.addButton(withTitle: "Стереть журнал")
                NSApp.activate(ignoringOtherApps: true)
                if alert.runModal() == .alertSecondButtonReturn { self.camera.queue.async { self.journal.erase() } }
            }
        }
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            status.stringValue = "Автозапуск: \(error.localizedDescription)"
            showPanel()
        }
        refresh()
    }

    private func setEnabled(_ on: Bool) {
        if on, !camera.session.isRunning || !enabled {
            waitTimer?.invalidate()
            waitTimer = nil
            startCamera { self.apply(true) }
        } else {
            apply(on)
        }
    }

    private func apply(_ on: Bool) {
        let changed = on != enabled
        waitTimer?.invalidate()
        waitTimer = nil
        enabled = on
        if on { followTrackpad() }
        camera.queue.async {
            self.engine.reset()
            self.lastHand = 0
            if self.controlling != on { self.journal.session(on: on) }
            self.controlling = on
        }
        if !on {
            camera.stop()
            preview.show([], aspect: 4.0 / 3)
            list.highlight(nil)
            ring.hide()
            status.stringValue = Self.idleText
        }
        // Видно, что сочетание сработало, даже если окно закрыто.
        if changed { hud.show(on ? "hand.point.up.left.fill" : "hand.raised.slash.fill", key: on ? "on" : "off", part: nil) }
        refresh()
    }

    private func refresh() {
        let title = enabled ? "Выключить управление" : "Включить управление"
        toggleButton.title = title
        toggleItem.title = title
        let isTaught = FileManager.default.fileExists(atPath: PoseModel.personalURL.path)
        forgetItem.isHidden = !isTaught
        // Пока урок не пройден, кнопка заметная: от него клики становятся надёжнее всего.
        lessonButton.bezelColor = isTaught ? nil : .controlAccentColor
        journalItem.state = UserDefaults.standard.bool(forKey: Self.journalKey) ? .off : .on
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        statusItem.button?.image = NSImage(systemSymbolName: enabled ? "hand.point.up.left.fill" : "hand.raised",
                                           accessibilityDescription: enabled ? "Жесты включены" : "Жесты выключены")
    }

    // Скорость и направление прокрутки берём у тачпада: настраивать отдельно ничего не нужно.
    private func followTrackpad() {
        func global(_ key: String) -> Any? { CFPreferencesCopyAppValue(key as CFString, kCFPreferencesAnyApplication) }
        let scaling = min(max(global("com.apple.trackpad.scaling") as? Double ?? 1, 0), 3)
        mouse.setNaturalScroll(global("com.apple.swipescrolldirection") as? Bool ?? true)
        let width = Double(NSScreen.main?.frame.width ?? 1500)
        camera.queue.async {
            self.engine.speed = 0.6 + 0.4 * scaling
            self.engine.screenWidth = width
        }
    }

    @objc private func showPanel() { panel.orderFrontRegardless() }

    private func openSettings(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }

    private func buildMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        toggleItem = menu.addItem(withTitle: "", action: #selector(toggle), keyEquivalent: "x")
        toggleItem.keyEquivalentModifierMask = [.control, .option]
        menu.addItem(withTitle: "Показать окно", action: #selector(showPanel), keyEquivalent: "")
        menu.addItem(withTitle: "Обучить на моей руке", action: #selector(startLesson), keyEquivalent: "")
        forgetItem = menu.addItem(withTitle: "Забыть мою руку", action: #selector(forgetLesson), keyEquivalent: "")
        menu.addItem(.separator())
        journalItem = menu.addItem(withTitle: "Записывать журнал жестов", action: #selector(toggleJournal), keyEquivalent: "")
        menu.addItem(withTitle: "Показать журнал…", action: #selector(showJournal), keyEquivalent: "")
        menu.addItem(.separator())
        loginItem = menu.addItem(withTitle: "Запускать при входе в систему", action: #selector(toggleLogin), keyEquivalent: "")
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

        lessonButton.target = self
        lessonButton.action = #selector(startLesson)
        lessonButton.bezelStyle = .rounded
        lessonButton.toolTip = "Около минуты: покажете каждый жест, сохранятся только точки руки"

        status.font = .systemFont(ofSize: 14, weight: .semibold)
        status.lineBreakMode = .byWordWrapping
        status.maximumNumberOfLines = 3
        let hint = NSTextField(labelWithString: "⌃⌥X — включить или выключить из любой программы")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [preview, status, toggleButton, hint, lessonButton, list])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        for view in [preview, status, toggleButton, lessonButton, list] as [NSView] {
            view.widthAnchor.constraint(equalToConstant: 336).isActive = true
        }
        preview.heightAnchor.constraint(equalToConstant: 210).isActive = true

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
    }

    // ⌃⌥X работает из любой программы и не требует разрешений.
    private func registerHotKey() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, data in
            Unmanaged<AppDelegate>.fromOpaque(data!).takeUnretainedValue().toggle()
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), nil)
        let result = RegisterEventHotKey(UInt32(kVK_ANSI_X), UInt32(controlKey | optionKey),
                            EventHotKeyID(signature: 0x48414E44, id: 1), GetApplicationEventTarget(), 0, &hotKey)
        if result != noErr { status.stringValue = "Сочетание ⌃⌥X занято другой программой. Включайте кнопкой ниже." }
    }
}
