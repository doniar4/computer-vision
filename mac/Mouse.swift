import AppKit

// Настоящие события мыши и клавиатуры. Нужен «Универсальный доступ».
// Камера даёт 30 кадров в секунду, поэтому курсор не прыгает сразу, а доплывает до цели
// 120 раз в секунду. Всё состояние живёт на своей очереди.
final class Mouse: Output {
    private let queue = DispatchQueue(label: "mouse", qos: .userInteractive)
    private var glide: DispatchSourceTimer?
    private var target = CGPoint.zero
    private var glideDragging = false
    private var smoothness = 1.0
    private var position = CGEvent(source: nil)?.location ?? .zero
    private var lastMove = 0.0 // последняя команда от руки
    private var lastPosted = 0.0 // последнее отправленное движение
    private var clicks = 1
    private var lastDown = 0.0
    private var lastDownAt = CGPoint.zero
    private var remainder = CGVector.zero
    private var wheelTimer: DispatchSourceTimer?
    private var wheelLeft = CGVector.zero // ещё не прокручено
    private var wheelSpeed = CGVector.zero // пикселей в секунду
    private var coasting = false

    func setSmoothness(_ value: Double) { queue.async { self.smoothness = value } }
    func flush() { queue.sync {} }

    func move(dx: Double, dy: Double, dragging: Bool) {
        queue.async { self.aim(dx, dy, dragging) }
    }
    func leftDown() { queue.async { self.stopWheel(); self.stopGlide(finish: false); self.pressLeft() } }
    func leftUp() { queue.async { self.stopGlide(finish: true); self.post(.leftMouseUp) } }
    func rightClick() { queue.async { self.stopWheel(); self.stopGlide(finish: false); self.pressRight() } }
    func scroll(dx: Double, dy: Double, phase: ScrollPhase) {
        queue.async { self.wheel(dx: dx, dy: dy, phase: phase) }
    }

    private func aim(_ dx: Double, _ dy: Double, _ dragging: Bool) {
        if glide == nil {
            syncWithRealCursor()
            target = position
        }
        lastMove = ProcessInfo.processInfo.systemUptime
        glideDragging = dragging
        target = clampToScreens(CGPoint(x: target.x + dx, y: target.y + dy))
        guard glide == nil else { return }
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0 / 120, leeway: .microseconds(500))
        timer.setEventHandler { [weak self] in self?.glideStep() }
        glide = timer
        timer.resume()
    }

    private func glideStep() {
        let part = 1 - exp(-(1.0 / 120) / (0.045 * smoothness))
        let (dx, dy) = ((target.x - position.x) * part, (target.y - position.y) * part)
        if hypot(target.x - position.x, target.y - position.y) < 0.3 {
            // Цель достигнута; таймер живёт ещё чуть-чуть, пока рука движется.
            if ProcessInfo.processInfo.systemUptime - lastMove > 0.2 { stopGlide(finish: false) }
            return
        }
        position = CGPoint(x: position.x + dx, y: position.y + dy)
        lastPosted = ProcessInfo.processInfo.systemUptime
        post(glideDragging ? .leftMouseDragged : .mouseMoved, dx: dx, dy: dy)
    }

    // Клик ставит курсор там, где он виден; конец перетаскивания доводит его до цели.
    private func stopGlide(finish: Bool) {
        guard glide != nil else { return }
        glide?.cancel()
        glide = nil
        if finish, glideDragging { position = target; post(.leftMouseDragged) }
        glideDragging = false
    }

    private func pressLeft() {
        syncWithRealCursor()
        let now = ProcessInfo.processInfo.systemUptime
        let near = hypot(position.x - lastDownAt.x, position.y - lastDownAt.y) < 12
        clicks = near && now - lastDown < max(0.6, NSEvent.doubleClickInterval) ? min(clicks + 1, 3) : 1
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
            wheelLeft = .zero
            wheelSpeed = .zero
            postWheel(0, 0, scroll: 1)
            wheelLeft = CGVector(dx: dx, dy: dy)
            startWheelTimer()
        case .changed:
            wheelLeft.dx += dx
            wheelLeft.dy += dy
            wheelSpeed.dx += (dx * 30 - wheelSpeed.dx) * 0.3
            wheelSpeed.dy += (dy * 30 - wheelSpeed.dy) * 0.3
        case .ended:
            postWheel(0, 0, scroll: 4)
            wheelLeft = .zero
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
            let part = 1 - exp(-(1.0 / 120) / (0.03 * smoothness))
            let step = CGVector(dx: wheelLeft.dx * part, dy: wheelLeft.dy * part)
            wheelLeft.dx -= step.dx
            wheelLeft.dy -= step.dy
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

    private func key(_ code: CGKeyCode, _ flags: CGEventFlags) {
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
