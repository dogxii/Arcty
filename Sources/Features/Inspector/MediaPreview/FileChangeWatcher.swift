import Foundation

/// Zero-CPU file modification watcher built on GCD DispatchSource (kqueue EVFILT_VNODE).
/// Used by InspectorDrawerView to hot-reload Markdown plans or images as claude / agy / opencode edit them.
public final class FileChangeWatcher: @unchecked Sendable {
    private var source: DispatchSourceFileSystemObject?
    private var fd: Int32 = -1

    public init() {}

    deinit {
        stop()
    }

    public func watch(url: URL, onChange: @escaping @Sendable () -> Void) {
        stop()
        let descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        self.fd = descriptor

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .rename, .delete, .extend],
            queue: DispatchQueue.global(qos: .utility)
        )
        src.setEventHandler {
            onChange()
        }
        src.setCancelHandler {
            close(descriptor)
        }
        self.source = src
        src.resume()
    }

    public func stop() {
        source?.cancel()
        source = nil
        fd = -1
    }
}
