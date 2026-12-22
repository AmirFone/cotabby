import AppKit
import ApplicationServices
import Darwin

/// File overview:
/// What Cotabby remembers about the apps it reads and hears keys for. Asking macOS for an app's
/// names is a LaunchServices lookup of a few tenths of a millisecond on the main thread, paid again
/// by every new `NSRunningApplication`, and both questions here came up at every key.

/// What a field read asks about the app that owns the field.
struct ApplicationIdentity: Equatable {
    let processIdentifier: pid_t
    let bundleIdentifier: String?
    let localizedName: String?
}

extension ApplicationIdentity {
    init(_ application: NSRunningApplication) {
        self.init(
            processIdentifier: application.processIdentifier,
            bundleIdentifier: application.bundleIdentifier,
            localizedName: application.localizedName
        )
    }
}

/// The identities of the processes whose fields have been read.
final class ApplicationIdentityCache {
    private var known: [pid_t: (identity: ApplicationIdentity, startTime: UInt64)] = [:]

    /// The app that owns `element` (`AXHelper.owningApplication`); nil when its process is not an app.
    func owner(of element: AXUIElement) -> ApplicationIdentity? {
        AXHelper.processIdentifier(of: element).flatMap(identity(ofProcess:))
    }

    func identity(ofProcess pid: pid_t) -> ApplicationIdentity? {
        // A pid is used again after its owner ends, so a process is told apart by when it started.
        // Not by the notice that an app ended: none is posted for an app without a Dock icon.
        let startTime = Self.startTime(of: pid)
        if let entry = known[pid], entry.startTime == startTime { return entry.identity }
        guard let application = NSRunningApplication(processIdentifier: pid) else { return nil }
        let identity = ApplicationIdentity(application)
        // A name an app that is still launching does not have yet is asked for again.
        if let startTime, identity.bundleIdentifier != nil, identity.localizedName != nil {
            known[pid] = (identity, startTime)
        }
        return identity
    }

    private static func startTime(of pid: pid_t) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }

    nonisolated deinit {}
}

/// The bundle ID of the app in front, kept from the activation notices, for what is noted at
/// every key inside the event tap's callback.
final class FrontmostAppRecord {
    private(set) var bundleIdentifier: String?

    init(
        center: NotificationCenter = NSWorkspace.shared.notificationCenter,
        frontmost: String? = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    ) {
        bundleIdentifier = frontmost
        center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] notice in
            guard let application = notice.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let bundleIdentifier = application.bundleIdentifier
            MainActor.assumeIsolated { self?.bundleIdentifier = bundleIdentifier }
        }
    }

    nonisolated deinit {}
}
