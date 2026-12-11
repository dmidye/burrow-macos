import AppKit
import Quartz

/// Finder-style drop rules: same disk moves, another disk copies. Option forces copy, Command forces move.
enum DropRules {
    static func fileURLs(_ info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                             options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    static func operation(for urls: [URL], into target: URL, mask: NSDragOperation) -> NSDragOperation {
        guard !urls.isEmpty, !urls.contains(where: { target.isInside($0) }) else { return [] }
        let move: NSDragOperation = mask.contains(.move) ? .move : .generic
        let canMove = mask.contains(.move) || mask.contains(.generic)
        if mask == .copy { return .copy }                                   // Option held
        if urls.allSatisfy({ $0.parentFolder.isSameFile(as: target) }) { return [] }  // already here
        if mask == .generic || mask == .move { return move }                // Command held
        if canMove && urls.allSatisfy({ sameVolume($0, target) }) { return move }
        if mask.contains(.copy) { return .copy }
        return canMove ? move : []
    }

    static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        func volume(_ url: URL) -> NSObject? {
            (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        }
        guard let va = volume(a), let vb = volume(b) else { return false }
        return va.isEqual(vb)
    }
}

extension FileListController {
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        row < items.count ? items[row].url as NSURL : nil
    }

    private func dropTarget(row: Int, operation: NSTableView.DropOperation) -> URL? {
        if operation == .on, row >= 0, row < items.count, items[row].isFolder { return items[row].url }
        return folder
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        let onFolder = dropOperation == .on && row >= 0 && row < items.count && items[row].isFolder
        if !onFolder { tableView.setDropRow(-1, dropOperation: .on) }
        guard let target = onFolder ? items[row].url : folder else { return [] }
        return DropRules.operation(for: DropRules.fileURLs(info), into: target, mask: info.draggingSourceOperationMask)
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        guard let target = dropTarget(row: row, operation: dropOperation), let current = folder else { return false }
        let urls = DropRules.fileURLs(info)
        let op = DropRules.operation(for: urls, into: target, mask: info.draggingSourceOperationMask)
        guard !op.isEmpty else { return false }
        FileOps.transfer(urls, into: target, mode: op == .copy ? .copy : .move, window: view.window) { [weak self] new in
            self?.reload(select: target.isSameFile(as: current) ? new : nil)
        }
        return true
    }
}

extension FileListController: QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        selectedItems.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        let selected = selectedItems
        return index < selected.count ? selected[index].url as NSURL : nil
    }

    /// Arrow keys (and Space to close) keep working while the preview has focus.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown else { return false }
        tableView.keyDown(with: event)
        return true
    }

    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: QLPreviewItem!) -> NSRect {
        guard let url = item?.previewItemURL,
              let row = items.firstIndex(where: { $0.url.isSameFile(as: url) }),
              let window = view.window else { return .zero }
        let column = tableView.column(withIdentifier: .nameColumn)
        guard column >= 0,
              let cell = tableView.view(atColumn: column, row: row, makeIfNecessary: false) as? NSTableCellView,
              let icon = cell.imageView else { return .zero }
        let rect = icon.convert(icon.bounds, to: nil)
        guard tableView.visibleRect.intersects(tableView.convert(rect, from: nil)) else { return .zero }
        return window.convertToScreen(rect)
    }
}
