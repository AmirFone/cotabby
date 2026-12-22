import AppKit

/// File overview:
/// Keeps Cotabby's inline panels (the word strip, the spelling bar, ghost text, the emoji picker,
/// the field indicator) out of what other people see when the writer shares or records the screen.
///
/// Why this exists: the panels show the writer's slips and the fixes offered for them. That is
/// useful to the writer and nobody else's business, and in a meeting with the screen shared a
/// spelling bar popping up over a message is an embarrassment the writer cannot prevent short of
/// switching Cotabby off first.
///
/// How: every window has a sharing type. The default lets other processes read its picture. Set to
/// `.none`, the window server draws the window on the writer's own display and leaves it out of the
/// frames it hands to screen sharing, recording and screenshots. That is one flag on a window that
/// already exists: no extra process, no capture of its own, nothing stored. Meeting apps that hide
/// their own overlays do the same thing (Electron's `setContentProtection` is this flag).
///
/// What it does not promise: Apple documents no API that guarantees a window stays out of a
/// capture, and reports differ on which macOS versions honour the flag for every capture path.
/// So the app can test it on the Mac it runs on (`ScreenShareVisibilityCheck`) and say what it
/// found, and nothing here claims more than the flag. A camera pointed at the screen sees
/// everything, as does a second display someone else is looking at.
///
/// One shared object, because the panels are built lazily by six controllers that know nothing
/// of each other, and the setting has to reach all of them at once. Each controller hands its
/// panel over once when it builds it (`protect`), and that is its whole part in this.
@MainActor
final class ScreenSharePrivacy {
    static let shared = ScreenSharePrivacy()

    /// On unless the writer turns it off. Read through `isOn`, which supplies that default.
    static let defaultsKey = "cotabbyHideFromScreenSharing"

    private let defaults: UserDefaults
    /// Weak: a panel that is torn down drops out by itself.
    private let windows = NSHashTable<NSWindow>.weakObjects()
    private var observer: NSObjectProtocol?
    private(set) var hidesPanels: Bool

    init(defaults: UserDefaults = .standard, notifications: NotificationCenter = .default) {
        self.defaults = defaults
        hidesPanels = Self.isOn(defaults: defaults)
        // The switch in Settings writes the key (`@AppStorage`); this hears every write to the
        // defaults and applies the key when it has changed. Posted on the thread that wrote, and
        // brought to the main one, where windows live, without holding the writing thread: an
        // observer registered on the main queue makes it wait, and learned words are stored off
        // the main thread, which waits for them when the app quits (`PersonalDataDisk`).
        observer = notifications.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: nil
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.readSetting() }
            } else {
                DispatchQueue.main.async { self?.readSetting() }
            }
        }
    }

    nonisolated deinit {}

    nonisolated static func isOn(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: defaultsKey) == nil ? true : defaults.bool(forKey: defaultsKey)
    }

    /// The sharing type a Cotabby panel gets. `.readOnly` is what AppKit gives every window.
    nonisolated static func sharingType(hidden: Bool) -> NSWindow.SharingType {
        hidden ? .none : .readOnly
    }

    /// Takes a panel under this setting, now and whenever the setting changes.
    func protect(_ window: NSWindow) {
        windows.add(window)
        window.sharingType = Self.sharingType(hidden: hidesPanels)
    }

    private func readSetting() {
        let wanted = Self.isOn(defaults: defaults)
        guard wanted != hidesPanels else { return }
        hidesPanels = wanted
        for window in windows.allObjects {
            window.sharingType = Self.sharingType(hidden: wanted)
        }
    }
}
