import AppKit
import Foundation

/// Observes external volume mount and unmount notifications with debouncing so multi-partition
/// disk attach/detach bursts coalesce cleanly before dispatching to `@MainActor` handlers.
final class VolumeMonitor: @unchecked Sendable {
    private let notificationCenter: NotificationCenter
    private let debounceMilliseconds: Int

    private let lock = NSLock()
    private var observerTokens: [NSObjectProtocol] = []
    private var debounceTask: Task<Void, Never>?
    private var pendingMount = false
    private var pendingUnmount = false
    private var onMountHandler: (@MainActor () -> Void)?
    private var onUnmountHandler: (@MainActor () -> Void)?

    init(
        notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        debounceMilliseconds: Int = 400
    ) {
        self.notificationCenter = notificationCenter
        self.debounceMilliseconds = max(50, debounceMilliseconds)
    }

    deinit {
        stop()
    }

    func start(
        onMount: @escaping @MainActor () -> Void,
        onUnmount: @escaping @MainActor () -> Void
    ) {
        stop()

        lock.lock()
        onMountHandler = onMount
        onUnmountHandler = onUnmount

        let mountToken = notificationCenter.addObserver(
            forName: NSWorkspace.didMountNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.recordEvent(isMount: true)
        }

        let unmountToken = notificationCenter.addObserver(
            forName: NSWorkspace.didUnmountNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.recordEvent(isMount: false)
        }

        observerTokens = [mountToken, unmountToken]
        lock.unlock()
    }

    func stop() {
        lock.lock()
        let tokens = observerTokens
        observerTokens.removeAll()
        debounceTask?.cancel()
        debounceTask = nil
        pendingMount = false
        pendingUnmount = false
        onMountHandler = nil
        onUnmountHandler = nil
        lock.unlock()

        for token in tokens {
            notificationCenter.removeObserver(token)
        }
    }

    private func recordEvent(isMount: Bool) {
        lock.lock()
        guard onMountHandler != nil || onUnmountHandler != nil else {
            lock.unlock()
            return
        }
        if isMount {
            pendingMount = true
        } else {
            pendingUnmount = true
        }
        debounceTask?.cancel()
        let delayMs = debounceMilliseconds
        debounceTask = Task.detached(priority: .utility) { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(delayMs))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.flushPendingEvents()
        }
        lock.unlock()
    }

    private func flushPendingEvents() {
        lock.lock()
        let shouldUnmount = pendingUnmount
        let shouldMount = pendingMount
        pendingUnmount = false
        pendingMount = false
        let unmountHandler = onUnmountHandler
        let mountHandler = onMountHandler
        debounceTask = nil
        lock.unlock()

        guard shouldUnmount || shouldMount else { return }
        Task { @MainActor in
            if shouldUnmount {
                unmountHandler?()
            }
            if shouldMount {
                mountHandler?()
            }
        }
    }
}
