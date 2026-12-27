import AppKit
import Combine
import LaunchAtLogin
import Logging

/// File overview:
/// Starts the long-lived services that power permissions, focus tracking, suggestion generation,
/// overlay rendering, acceptance, and app updates. Dependency construction now lives in
/// `CotabbyAppEnvironment`, while `AppDelegate` focuses on lifecycle wiring and cross-subsystem
/// subscriptions.
///
/// In React terms, this is the top-level container that owns the long-lived stores/services.
/// SwiftUI renders views from these objects, but the view layer does not create or own them.
///
/// App lifecycle callbacks happen on the main thread; marking this type clarifies actor expectations.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let permissionManager: PermissionManager
    let runtimeModel: RuntimeBootstrapModel
    let modelDownloadManager: ModelDownloadManager
    let focusModel: FocusTrackingModel
    let inputMonitor: InputMonitor
    let appUpdateManager: AppUpdateManager
    let permissionGuidanceController: PermissionGuidanceController
    let suggestionSettings: SuggestionSettingsModel
    let foundationModelAvailabilityService: FoundationModelAvailabilityService
    let powerSourceMonitor: PowerSourceMonitor
    let suggestionCoordinator: SuggestionCoordinator
    let inlineCommandCoordinator: InlineCommandCoordinator
    let welcomeCoordinator: WelcomeCoordinator
    let settingsCoordinator: SettingsCoordinator

    private let activationIndicatorController: ActivationIndicatorController
    private let focusDebugOverlayController: FocusDebugOverlayController?
    /// Retained for the app's lifetime because the environment owns its own `cancellables` (the only
    /// subscriptions wiring the focus-poll-interval setting and the global-toggle hotkey rebind to the
    /// runtime). If the environment deallocated when `init` returned, those subscriptions would be
    /// cancelled and both settings would silently stop working until the next relaunch.
    private let environment: CotabbyAppEnvironment
    var problemNotes: ProblemNoteController { environment.problemNotes }
    private var cancellables = Set<AnyCancellable>()
    private var didStartServices = false
    /// Present only under `-cotabby-e2e-commands <file>`: types into the live test host so the
    /// end-to-end tests can run with real key events. See `E2EKeyDriver`.
    private var e2eKeyDriver: E2EKeyDriver?

    override init() {
        CotabbyLogger.bootstrap()

        // Build the dependency graph once up front so every scene/view observes the same
        // long-lived objects for the entire app session.
        let environment = CotabbyAppEnvironment()
        self.environment = environment
        permissionManager = environment.permissionManager
        runtimeModel = environment.runtimeModel
        modelDownloadManager = environment.modelDownloadManager
        focusModel = environment.focusModel
        inputMonitor = environment.inputMonitor
        appUpdateManager = environment.appUpdateManager
        permissionGuidanceController = environment.permissionGuidanceController
        suggestionSettings = environment.suggestionSettings
        foundationModelAvailabilityService = environment.foundationModelAvailabilityService
        powerSourceMonitor = environment.powerSourceMonitor
        suggestionCoordinator = environment.suggestionCoordinator
        inlineCommandCoordinator = environment.inlineCommandCoordinator
        welcomeCoordinator = environment.welcomeCoordinator
        settingsCoordinator = environment.settingsCoordinator
        activationIndicatorController = environment.activationIndicatorController
        focusDebugOverlayController = environment.focusDebugOverlayController
        super.init()

        // These closures bridge events across subsystems without forcing those subsystems
        // to know about each other directly.
        runtimeModel.onWillReloadModel = { [weak suggestionCoordinator] in
            suggestionCoordinator?.prepareForRuntimeModelSwitch()
        }

        modelDownloadManager.onModelDirectoryChanged = { [weak self] in
            self?.handleModelDirectoryChange()
        }

        // Combine subscriptions keep the app's long-lived services in sync as permission and
        // focus state changes over time.
        permissionManager.$inputMonitoringGranted
            .sink { [weak self] _ in
                self?.inputMonitor.refresh()
            }
            .store(in: &cancellables)
        // `@Published` tells its subscribers just before the value is stored, and `refresh` reads
        // the stored value: at a grant it still read "not granted", removed the taps it did not
        // have, and nothing called it again, so Cotabby heard no key until it was relaunched.
        // The same news one turn later finds the new value in place.
        permissionManager.$inputMonitoringGranted
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.inputMonitor.refresh()
            }
            .store(in: &cancellables)

        suggestionSettings.$selectedEngine
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.startRuntimeIfPreferredEngineRequiresIt()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: UserDefaults.standard)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.followWordStripSetting()
            }
            .store(in: &cancellables)

        focusModel.$snapshot
            .sink { [weak self] snapshot in
                self?.updateActivationIndicator(for: snapshot)
                self?.focusDebugOverlayController?.update(for: snapshot)
            }
            .store(in: &cancellables)

        // Focus may stay on the same field while a menu action pauses or resumes Cotabby. React to
        // settings snapshots too so the field-edge indicator cannot remain visible during a pause.
        suggestionSettings.snapshotPublisher
            .dropFirst()
            .sink { [weak self] settings in
                guard let self else { return }
                self.updateActivationIndicator(for: self.focusModel.snapshot, settings: settings)
            }
            .store(in: &cancellables)

        if let focusDebugOverlayController {
            focusModel.$latestPollEvent
                .compactMap { $0 }
                .sink { [weak focusDebugOverlayController] pollEvent in
                    focusDebugOverlayController?.updateFocusPolling(event: pollEvent)
                }
                .store(in: &cancellables)
        }

        suggestionCoordinator.$visualContextStatus
            .combineLatest(suggestionCoordinator.$latestVisualContextText)
            .sink { [weak self] status, excerpt in
                self?.focusDebugOverlayController?.updateVisualContext(
                    status: status,
                    excerpt: excerpt
                )
            }
            .store(in: &cancellables)

    }

    /// Starts runtime and polling services once AppKit reports that app launch finished.
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !Self.isRunningUnderXCTest else {
            CotabbyLogger.app.info("Unit test host detected; skipping production service startup")
            return
        }

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        CotabbyLogger.app.info(
            "Cotabby \(version) (build \(build)) launching on macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
        )
        applyLaunchAtLoginDefaultIfNeeded()
        startRuntimeIfPreferredEngineRequiresIt()
        focusModel.start()
        inputMonitor.start()
        appUpdateManager.start()
        suggestionCoordinator.start()
        inlineCommandCoordinator.start()
        welcomeCoordinator.presentIfNeeded()
        welcomeCoordinator.presentPermissionReminderIfNeeded()
        didStartServices = true
        CotabbyLogger.app.info("All services started")
        e2eKeyDriver = E2EKeyDriver.startIfRequested()
        e2eKeyDriver?.onShowSettings = { [weak self] in self?.settingsCoordinator.showSettings() }
        runScreenShareCheckIfRequested()

        // A manual cold launch must remain recoverable after the user hides the only status item.
        // Login-item launches stay silent so hiding the icon does not make Settings appear after
        // every sign-in. The development argument deliberately overrides both policies.
        let wasSettingsExplicitlyRequested =
            ProcessInfo.processInfo.arguments.contains("-cotabby-open-settings")
        let shouldShowSettings = MenuBarRecoveryPolicy.shouldShowSettingsOnColdLaunch(
            isMenuBarIconVisible: suggestionSettings.isMenuBarIconVisible,
            wasLaunchedAtLogin: LaunchAtLogin.wasLaunchedAtLogin,
            wasSettingsExplicitlyRequested: wasSettingsExplicitlyRequested
        )
        if shouldShowSettings {
            if !suggestionSettings.isMenuBarIconVisible && !wasSettingsExplicitlyRequested {
                CotabbyLogger.app.info(
                    "Opening Settings because Cotabby launched with its menu bar icon hidden"
                )
            }
            settingsCoordinator.showSettings()
        }
    }

    /// Launch Services sends a reopen event when the user opens Cotabby while this accessory app is
    /// already running. When the status item is hidden, Settings is the app's only visible recovery
    /// surface, so reopening must reveal it instead of leaving the user with no apparent response.
    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        if MenuBarRecoveryPolicy.shouldLetAppKitHandleReopen(
            isMenuBarIconVisible: suggestionSettings.isMenuBarIconVisible,
            hasVisibleWindows: flag,
            isSettingsWindowOpen: settingsCoordinator.isSettingsWindowOpen
        ) {
            // Let AppKit activate the app and bring the existing Settings window forward.
            return true
        }

        CotabbyLogger.app.info("Opening Settings because Cotabby was reopened with its menu bar icon hidden")
        settingsCoordinator.showSettings()
        return false
    }

    /// One-time default: enable Open at Login for every user (new and existing) the first time this
    /// build runs. The applied-flag persists the decision so any later opt-out the user makes is
    /// respected on subsequent launches and we only ever flip the toggle once per user.
    private func applyLaunchAtLoginDefaultIfNeeded() {
        let appliedKey = "cotabbyLaunchAtLoginDefaultApplied"
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: appliedKey) else { return }
        LaunchAtLogin.isEnabled = true
        defaults.set(true, forKey: appliedKey)
        CotabbyLogger.app.info("Applied default Open at Login = true (one-time)")
    }

    /// Synchronously releases native runtime resources before AppKit calls `exit()`.
    ///
    /// `exit()` runs C++ static destructors that tear down the Metal device. If llama contexts
    /// are still live at that point, `ggml_metal_rsets_free` aborts. We MUST release them first
    /// — but we cannot use `.terminateLater` to do it: a deferred reply leaves the app alive
    /// long enough that macOS's "Quit & Reopen" TCC handshake (after a permission grant) does
    /// not propagate the new grant to the relaunched process, leaving users stuck on the
    /// permission reminder forever.
    ///
    /// The compromise: stop new work synchronously, then call `shutdownSync` which blocks up to
    /// ~1.5s for in-flight `generate()` calls to drain before forcing `engine.unloadModel()`.
    /// In the common case (no autocomplete mid-flight) this returns in milliseconds. If a
    /// generation is genuinely stuck, we accept the small risk of the original ggml crash over
    /// the larger UX bug of a broken permission flow.
    /// Under `-cotabby-screen-share-check`: runs the same test as Settings → Appearance → Check Now
    /// once the app is up and prints the answer, so a build can be checked from a script
    /// (`open -a "Cotabby Dev" --stdout <file> --args -cotabby-screen-share-check`).
    private func runScreenShareCheckIfRequested() {
        guard ProcessInfo.processInfo.arguments.contains("-cotabby-screen-share-check") else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let outcome = await ScreenShareVisibilityCheck.run()
            let line = "screen-share-check: \(outcome.summary)"
            CotabbyLogger.app.notice("\(line)")
            print(line)
            fflush(stdout)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Lines of the training record still on their way to the file are written before the app goes.
        TrainingLog.backgroundDisk.sync {}
        // The same for the writer's learned words and phrases (`PersonalDataDisk`).
        PersonalDataDisk.waitUntilWritten()
        environment.inferenceProfiler.waitUntilWritten()
        guard didStartServices else {
            return
        }

        CotabbyLogger.app.info("Cotabby terminating, releasing services")
        activationIndicatorController.hide(reason: "Activation indicator hidden because Cotabby is terminating.")
        focusDebugOverlayController?.hide()
        suggestionCoordinator.stop()
        inlineCommandCoordinator.stop()
        inputMonitor.stop()
        focusModel.stop()

        runtimeModel.shutdownSync(timeoutSeconds: 1.5)
    }

    /// Shows or hides the field-edge Cotabby icon based on focus state, global enable, per-app
    /// disable rules, and the user's indicator toggle.
    private func updateActivationIndicator(
        for snapshot: FocusSnapshot,
        settings: SuggestionSettingsSnapshot? = nil
    ) {
        let settings = settings ?? suggestionSettings.snapshot
        guard settings.isGloballyEnabled,
              !settings.isTemporarilyPaused,
              !settings.disabledAppBundleIdentifiers.contains(snapshot.bundleIdentifier ?? ""),
              case .supported = snapshot.capability,
              let context = snapshot.context
        else {
            activationIndicatorController.hide(reason: "Activation indicator hidden.")
            return
        }

        activationIndicatorController.show(
            enabled: suggestionSettings.showIndicator,
            caretRect: context.caretRect,
            inputFrameRect: context.inputFrameRect
        )
    }

    /// Warm the local runtime only when the user is actually on a local engine path.
    /// This avoids noisy startup failures and wasted work for Apple Intelligence users.
    private func startRuntimeIfPreferredEngineRequiresIt() {
        let stripReplacesGhostText = WordPredictionController.isEnabledInDefaults
        ghostTextModelIsHeldForStripSetting = stripReplacesGhostText
        switch suggestionSettings.selectedEngine {
        // While the word strip is on, ghost text is never generated (the strip owns Tab), so
        // the ghost-text model would be loaded for nothing: 3.8 to 5 GB of memory held next to
        // the strip's own model, on a Mac that is also running the writer's apps. Measured in
        // the running app, the ghost-text model was 5.0 of the 9.2 GB it had mapped.
        case .llamaOpenSource where !stripReplacesGhostText:
            runtimeModel.startIfNeeded()
        case .llamaOpenSource, .appleIntelligence, .openAICompatible:
            // Switching away must release Metal buffers and the mapped GGUF. Otherwise an Ollama
            // user still pays the duplicate memory cost the external endpoint is meant to avoid.
            runtimeModel.stop()
        }
    }

    /// The word strip's switch as it stood when the ghost-text model was last started or
    /// stopped for it; the model follows the switch when it is changed in Settings.
    private var ghostTextModelIsHeldForStripSetting: Bool?

    /// Settings → Writing → Show Next-Word Predictions was switched: with the strip off ghost
    /// text is back, and its model is loaded again. The switch is a plain defaults key, and
    /// defaults change for many reasons, so nothing happens unless that key did.
    private func followWordStripSetting() {
        guard let held = ghostTextModelIsHeldForStripSetting,
              held != WordPredictionController.isEnabledInDefaults else { return }
        startRuntimeIfPreferredEngineRequiresIt()
    }

    /// Model availability can change after downloads or manual file drops. Re-scan first, then
    /// warm the runtime only if the current engine choice needs it.
    private func handleModelDirectoryChange() {
        runtimeModel.refreshAvailableModels()
        startRuntimeIfPreferredEngineRequiresIt()
    }

    /// Xcode's app-hosted unit tests launch the real menu-bar app binary before loading the test
    /// bundle. Those tests instantiate focused services directly, so starting global taps, focus
    /// polling, Sparkle, and the llama runtime in the host process only adds side effects and can
    /// crash before a test assertion runs. The environment variable is supplied by XCTest only.
    static var isRunningUnderXCTest: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
}
