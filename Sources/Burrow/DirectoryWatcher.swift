import Foundation

/// Calls `onChange` (on the main queue, debounced) when the watched folder's entries change.
final class DirectoryWatcher {
    var onChange: (() -> Void)?
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?

    func watch(_ url: URL) {
        stop()
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename, .link, .attrib], queue: .main)
        src.setEventHandler { [weak self] in self?.fireSoon() }
        src.setCancelHandler { close(fd) }
        source = src
        src.resume()
    }

    func stop() {
        pending?.cancel()
        source?.cancel()
        source = nil
    }

    private func fireSoon() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.onChange?() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    deinit { stop() }
}
