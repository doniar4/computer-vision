import AppKit

// Раскладывает каждый сдвиг поровну на время одного кадра камеры: скорость между кадрами
// не скачет. В темноте камера снимает реже, поэтому время кадра измеряем.
struct EvenPath {
    private var lastAdd = 0.0
    private var ticks = 4.0 // шагов по 1/120 секунды на кадр
    private var waiting: [(dx: Double, dy: Double, left: Int)] = []
    private var carry = CGVector.zero // ещё не пройдено

    mutating func add(_ dx: Double, _ dy: Double) {
        let now = ProcessInfo.processInfo.systemUptime, gap = (now - lastAdd) * 120
        lastAdd = now
        if gap < 12 { ticks += (gap - ticks) * 0.2 }
        let n = max(2, Int(ticks.rounded()))
        waiting.append((dx / Double(n), dy / Double(n), n))
    }

    mutating func next() -> CGVector {
        var sum = CGVector.zero
        for i in waiting.indices {
            sum.dx += waiting[i].dx
            sum.dy += waiting[i].dy
            waiting[i].left -= 1
        }
        waiting.removeAll { $0.left == 0 }
        carry.dx += sum.dx
        carry.dy += sum.dy
        // Скругляем стыки между кадрами; остаток не теряется, а доезжает следом.
        let step = CGVector(dx: carry.dx * 0.3, dy: carry.dy * 0.3)
        carry.dx -= step.dx
        carry.dy -= step.dy
        return step
    }
}

// Настоящие события мыши и клавиатуры. Нужен «Универсальный доступ».
// Камера даёт 30 кадров в секунду, поэтому курсор не прыгает сразу, а доплывает до цели
// 120 раз в секунду. Всё состояние живёт на своей очереди.
final class Mouse: Output {
    private let queue = DispatchQueue(label: "mouse", qos: .userInteractive)
    private var glide: DispatchSourceTimer?
    private var target = CGPoint.zero
    private var glideDragging = false
    private var cursorPath = EvenPath()
    private var wheelPath = EvenPath()
    private var position = CGEvent(source: nil)?.location ?? .zero
    private var lastMove = 0.0 // последняя команда от руки
    private var lastPosted = 0.0 // последнее отправленное движение
    private var clicks = 1
    private var lastDown = 0.0
    private var lastDownAt = CGPoint.zero
    private var remainder = CGVector.zero
    private var wheelTimer: DispatchSourceTimer?
    private var wheelSpeed = CGVector.zero // пикселей в секунду
    private var coasting = false
    private var scrollSign = 1.0

    func flush() { queue.sync {} }
    func setNaturalScroll(_ on: Bool) { queue.async { self.scrollSign = on ? 1 : -1 } }

    func move(dx: Double, dy: Double, dragging: Bool) {
        queue.async { self.aim(dx, dy, dragging) }
    }
    func leftDown() { queue.async { self.stopWheel(); self.stopGlide(finish: false); self.pressLeft() } }
    func leftUp() { queue.async { self.stopGlide(finish: true); self.post(.leftMouseUp) } }
    func rightClick() { queue.async { self.stopWheel(); self.stopGlide(finish: false); self.pressRight() } }
    func scroll(dx: Double, dy: Double, phase: ScrollPhase) {
        queue.async { self.wheel(dx: dx * self.scrollSign, dy: dy * self.scrollSign, phase: phase) }
    }

    private func aim(_ dx: Double, _ dy: Double, _ dragging: Bool) {
        if glide == nil {
            syncWithRealCursor()
            target = position
        }
        lastMove = ProcessInfo.processInfo.systemUptime
        glideDragging = dragging
        let old = target
        target = clampToScreens(CGPoint(x: target.x + dx, y: target.y + dy))
        cursorPath.add(target.x - old.x, target.y - old.y)
        guard glide == nil else { return }
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0 / 120, leeway: .microseconds(500))
        timer.setEventHandler { [weak self] in self?.glideStep() }
        glide = timer
        timer.resume()
    }

    private func glideStep() {
        let step = cursorPath.next()
        if hypot(step.dx, step.dy) < 0.02 {
            if ProcessInfo.processInfo.systemUptime - lastMove > 0.2 { stopGlide(finish: false) }
            return
        }
        position = CGPoint(x: position.x + step.dx, y: position.y + step.dy)
        lastPosted = ProcessInfo.processInfo.systemUptime
        post(glideDragging ? .leftMouseDragged : .mouseMoved, dx: step.dx, dy: step.dy)
    }

    // Клик ставит курсор там, где он виден; конец перетаскивания доводит его до цели.
    private func stopGlide(finish: Bool) {
        guard glide != nil else { return }
        glide?.cancel()
        glide = nil
        cursorPath = EvenPath()
        if finish, glideDragging { position = target; post(.leftMouseDragged) }
        glideDragging = false
    }

    private func pressLeft() {
        syncWithRealCursor()
        let now = ProcessInfo.processInfo.systemUptime
        let near = hypot(position.x - lastDownAt.x, position.y - lastDownAt.y) < 12
        clicks = near && now - lastDown < max(0.9, NSEvent.doubleClickInterval) ? min(clicks + 1, 3) : 1
        lastDown = now
        lastDownAt = position
        post(.leftMouseDown)
    }

    private func pressRight() {
        syncWithRealCursor()
        clicks = 1
        post(.rightMouseDown, button: .right)
        post(.rightMouseUp, button: .right)
    }

    // Прокрутка идёт теми же мелкими шагами, что и курсор, а после броска катится по инерции.
    private func wheel(dx: Double, dy: Double, phase: ScrollPhase) {
        switch phase {
        case .began:
            stopWheel()
            wheelPath = EvenPath()
            wheelSpeed = .zero
            postWheel(0, 0, scroll: 1)
            wheelPath.add(dx, dy)
            startWheelTimer()
        case .changed:
            wheelPath.add(dx, dy)
            wheelSpeed.dx += (dx * 30 - wheelSpeed.dx) * 0.3
            wheelSpeed.dy += (dy * 30 - wheelSpeed.dy) * 0.3
        case .ended:
            postWheel(0, 0, scroll: 4)
            wheelPath = EvenPath()
            if hypot(wheelSpeed.dx, wheelSpeed.dy) > 250 {
                coasting = true
                postWheel(0, 0, momentum: 1)
            } else {
                stopWheel()
            }
        }
    }

    private func startWheelTimer() {
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0 / 120, leeway: .microseconds(500))
        timer.setEventHandler { [weak self] in self?.wheelStep() }
        wheelTimer = timer
        timer.resume()
    }

    private func wheelStep() {
        if coasting {
            wheelSpeed.dx *= 0.975
            wheelSpeed.dy *= 0.975
            if hypot(wheelSpeed.dx, wheelSpeed.dy) < 20 { stopWheel(); return }
            postWheel(wheelSpeed.dx / 120, wheelSpeed.dy / 120, momentum: 2)
        } else {
            let step = wheelPath.next()
            postWheel(step.dx, step.dy, scroll: 2)
        }
    }

    private func stopWheel() {
        wheelTimer?.cancel()
        wheelTimer = nil
        if coasting { postWheel(0, 0, momentum: 3) }
        coasting = false
    }

    private func postWheel(_ dx: Double, _ dy: Double, scroll: Int64 = 0, momentum: Int64 = 0) {
        // Дробные доли пикселя копим, чтобы медленная прокрутка не терялась.
        remainder.dx += dx
        remainder.dy += dy
        let (x, y) = (remainder.dx.rounded(), remainder.dy.rounded())
        if x == 0, y == 0, scroll == 2 || momentum == 2 { return }
        remainder.dx -= x
        remainder.dy -= y
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                  wheel1: Int32(y), wheel2: Int32(x), wheel3: 0) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: scroll)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        event.post(tap: .cghidEventTap)
    }

    // Пальцы влево — следующий рабочий стол справа, как на тачпаде.
    func swipe(_ direction: Swipe) {
        let arrows: [Swipe: CGKeyCode] = [.left: 124, .right: 123, .up: 126, .down: 125]
        queue.async { self.key(arrows[direction]!, [.maskControl, .maskSecondaryFn, .maskNumericPad]) }
    }

    func run(_ command: Command) {
        queue.async {
            switch command {
            // ⌘[ и ⌘] — назад и вперёд в браузерах, Finder и большинстве программ.
            case .back: self.key(33, .maskCommand)
            case .forward: self.key(30, .maskCommand)
            case .desktop: self.key(103, .maskSecondaryFn)
            case .nextTab: self.key(48, .maskControl)
            case .previousTab: self.key(48, [.maskControl, .maskShift])
            case .minimize: self.key(46, .maskCommand)
            case .apps: self.openApps()
            case .louder: self.mediaKey(0)
            case .quieter: self.mediaKey(1)
            case .playPause: self.mediaKey(16)
            }
        }
    }

    // Список программ: «Программы» в новых macOS, Launchpad в старых.
    private func openApps() {
        let paths = ["/System/Applications/Apps.app", "/System/Applications/Launchpad.app"]
        if let path = paths.first(where: FileManager.default.fileExists) { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
    }

    // Клавиши громкости и паузы: система сама покажет привычный значок.
    private func mediaKey(_ code: Int) {
        for state in [0xA, 0xB] { // нажата, отпущена
            NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: .init(rawValue: UInt(state << 8)),
                               timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                               data1: code << 16 | state << 8, data2: -1)?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    func zoom(_ zoomIn: Bool) { queue.async { self.key(zoomIn ? 24 : 27, .maskCommand) } }

    // Если курсор подвинули обычной мышью или тачпадом, продолжаем оттуда.
    private func syncWithRealCursor() {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastPosted > 0.3, let real = CGEvent(source: nil)?.location { position = real }
    }

    private func post(_ type: CGEventType, button: CGMouseButton = .left, dx: Double = 0, dy: Double = 0) {
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type,
                                  mouseCursorPosition: position, mouseButton: button) else { return }
        if type != .mouseMoved { event.setIntegerValueField(.mouseEventClickState, value: Int64(clicks)) }
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx.rounded()))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy.rounded()))
        event.post(tap: .cghidEventTap)
    }

    // Печатают ли сейчас на настоящей клавиатуре. Клавиши, которые нажали мы сами, не в счёт.
    private let keyLock = NSLock()
    private var ownKeyAt = 0.0
    var isTyping: Bool {
        let ago = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown)
        let own = ProcessInfo.processInfo.systemUptime - keyLock.withLock { ownKeyAt }
        return ago < 0.7 && ago < own - 0.05
    }

    private func key(_ code: CGKeyCode, _ flags: CGEventFlags) {
        keyLock.withLock { ownKeyAt = ProcessInfo.processInfo.systemUptime }
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }

    private func clampToScreens(_ p: CGPoint) -> CGPoint {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        let screens = ids.prefix(Int(count)).map(CGDisplayBounds)
        if screens.contains(where: { $0.contains(p) }) { return p }
        let options = screens.map { r in
            CGPoint(x: min(max(p.x, r.minX), r.maxX - 1), y: min(max(p.y, r.minY), r.maxY - 1))
        }
        return options.min { hypot($0.x - p.x, $0.y - p.y) < hypot($1.x - p.x, $1.y - p.y) } ?? p
    }
}
