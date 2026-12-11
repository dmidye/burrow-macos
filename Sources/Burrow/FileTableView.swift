import AppKit

protocol FileTableKeyHandler: AnyObject {
    /// Return true if the key was handled.
    func fileTable(_ table: FileTableView, handle event: NSEvent) -> Bool
}

final class FileTableView: NSTableView {
    weak var keyHandler: FileTableKeyHandler?

    override func keyDown(with event: NSEvent) {
        if keyHandler?.fileTable(self, handle: event) == true { return }
        super.keyDown(with: event)
    }

    /// Right-click acts on the row under the mouse (or on the folder itself when over empty space).
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row < 0 {
            deselectAll(nil)
        } else if !selectedRowIndexes.contains(row) {
            selectRowIndexes([row], byExtendingSelection: false)
        }
        return super.menu(for: event)
    }
}

extension NSUserInterfaceItemIdentifier {
    static let nameColumn = NSUserInterfaceItemIdentifier("name")
    static let sizeColumn = NSUserInterfaceItemIdentifier("size")
    static let modifiedColumn = NSUserInterfaceItemIdentifier("modified")
    static let kindColumn = NSUserInterfaceItemIdentifier("kind")
}

/// Icon + name. The name field turns editable only while renaming.
final class NameCell: NSTableCellView {
    init(delegate: NSTextFieldDelegate) {
        super.init(frame: .zero)
        identifier = .nameColumn
        let icon = NSImageView()
        icon.imageScaling = .scaleProportionallyUpOrDown
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingMiddle
        label.delegate = delegate
        for v in [icon, label] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        imageView = icon
        textField = label
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}

/// Plain gray text for the Size, Date Modified and Kind columns.
final class TextCell: NSTableCellView {
    init(identifier id: NSUserInterfaceItemIdentifier, alignment: NSTextAlignment, monospacedDigits: Bool) {
        super.init(frame: .zero)
        identifier = id
        let label = NSTextField(labelWithString: "")
        label.alignment = alignment
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        if monospacedDigits {
            label.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        }
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}
