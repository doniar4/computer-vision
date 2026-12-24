import AppKit

// Подсказка в окне: что показать и что произойдёт. Строка распознанного жеста подсвечивается,
// поэтому по этому списку удобно тренироваться.
final class GestureList: NSStackView {
    private static let rows: [(sign: String, move: String, action: String, pose: Pose?)] = [
        ("☝️", "вести кистью", "курсор", .point),
        ("🤏", "свести и отпустить", "клик (два — двойной)", .pinch),
        ("🤏", "свести и вести", "перетащить, выделить", .pinch),
        ("🤏", "свести и подержать", "правый клик", .pinch),
        ("🤘", "показать", "правый клик сразу", .horns),
        ("✌️", "вести", "прокрутка", .two),
        ("3 пальца", "вбок", "рабочие столы", .three),
        ("3 пальца", "вверх / вниз", "все окна / программы", .three),
        ("4 пальца", "вбок, без большого", "вкладки", .four),
        ("4 пальца", "вверх / вниз", "программы / свернуть", .four),
        ("🤙", "вверх / вниз", "громкость", .call),
        ("🤙", "подержать", "рабочий стол", .call),
        ("👍 👎", "подержать", "вперёд / назад", .thumb),
        ("✋✋", "подержать", "пауза и пуск музыки", nil),
        ("🤏🤏", "врозь / вместе", "масштаб", nil),
        ("✋ ✊", "отдых", "переставить руку", .palm),
    ]
    private var lines: [NSView] = []
    private var active: Pose?

    convenience init(width: CGFloat) {
        self.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 0
        for row in Self.rows {
            let labels = [(row.sign, 52.0), (row.move, 112.0), (row.action, 0.0)].enumerated().map { i, cell in
                let label = NSTextField(labelWithString: cell.0)
                label.font = .systemFont(ofSize: 11, weight: i == 2 ? .medium : .regular)
                label.textColor = i == 2 ? .labelColor : .secondaryLabelColor
                if cell.1 > 0 { label.widthAnchor.constraint(equalToConstant: cell.1).isActive = true }
                return label
            }
            let line = NSStackView(views: labels)
            line.spacing = 4
            line.edgeInsets = NSEdgeInsets(top: 2, left: 6, bottom: 2, right: 6)
            line.wantsLayer = true
            line.layer?.cornerRadius = 5
            line.widthAnchor.constraint(equalToConstant: width).isActive = true
            line.setAccessibilityLabel("\(row.sign), \(row.move): \(row.action)")
            addArrangedSubview(line)
            lines.append(line)
        }
    }

    func highlight(_ pose: Pose?) {
        let pose = pose == .fist ? .palm : pose
        guard pose != active else { return }
        active = pose
        for (row, view) in zip(Self.rows, lines) {
            let on = pose != nil && row.pose == pose
            view.layer?.backgroundColor = on ? NSColor.controlAccentColor.withAlphaComponent(0.3).cgColor : nil
        }
    }
}
