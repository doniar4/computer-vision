import AppKit

// Настоящие события мыши и клавиатуры. Нужен «Универсальный доступ».
final class Mouse: Output {
    private var position = CGEvent(source: nil)?.location ?? .zero
    private var lastMove = 0.0
    private var clicks = 1
    private var lastDown = 0.0
    private var lastDownAt = CGPoint.zero
    private var remainder = CGVector.zero

    func move(dx: Double, dy: Double, dragging: Bool) {
        syncWithRealCursor()
        let target = CGPoint(x: position.x + dx, y: position.y + dy)
        position = clampToScreens(target)
        post(dragging ? .leftMouseDragged : .mouseMoved, dx: dx, dy: dy)
    }

    func leftDown() {
        syncWithRealCursor()
        let now = ProcessInfo.processInfo.systemUptime
        let near = hypot(position.x - lastDownAt.x, position.y - lastDownAt.y) < 12
        clicks = near && now - lastDown < max(0.6, NSEvent.doubleClickInterval) ? min(clicks + 1, 3) : 1
        lastDown = now
        lastDownAt = position
        post(.leftMouseDown)
    }

    func leftUp() { post(.leftMouseUp) }

    func rightClick() {
        syncWithRealCursor()
        clicks = 1
        post(.rightMouseDown, button: .right)
        post(.rightMouseUp, button: .right)
    }

    func scroll(dx: Double, dy: Double, phase: ScrollPhase) {
        // Дробные доли пикселя копим, чтобы медленная прокрутка не терялась.
        remainder.dx += dx
        remainder.dy += dy
        let (x, y) = (remainder.dx.rounded(), remainder.dy.rounded())
        remainder.dx -= x
        remainder.dy -= y
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                  wheel1: Int32(y), wheel2: Int32(x), wheel3: 0) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        let code: Int64 = phase == .began ? 1 : phase == .changed ? 2 : 4
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: code)
        event.post(tap: .cghidEventTap)
    }

    // Пальцы влево — следующий рабочий стол справа, как на тачпаде.
    func swipe(_ direction: Swipe) {
        let arrows: [Swipe: CGKeyCode] = [.left: 124, .right: 123, .up: 126, .down: 125]
        key(arrows[direction]!, [.maskControl, .maskSecondaryFn, .maskNumericPad])
    }

    func zoom(_ zoomIn: Bool) { key(zoomIn ? 24 : 27, .maskCommand) }

    // Если курсор подвинули обычной мышью или тачпадом, продолжаем оттуда.
    private func syncWithRealCursor() {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastMove > 0.3, let real = CGEvent(source: nil)?.location { position = real }
        lastMove = now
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
