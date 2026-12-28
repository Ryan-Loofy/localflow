import AppKit
import ApplicationServices
import AVFoundation
import IOKit.hidsystem
import ServiceManagement

@MainActor
final class ApplicationController: NSObject {
    let configStore: ConfigStore
    private(set) var settings: AppSettings
    private let pill = FloatingPillController()
    private let servers = BundledServers()
    private var setupWindow: SetupWindowController?
    private var dictionaryWindow: DictionaryWindowController?
    /// The last text LocalFlow typed, in memory only, so a misheard word can be corrected.
    private(set) var lastDictation: String?
    private var lastError: String?

    private lazy var coordinator: DictationCoordinator = {
        let coordinator = DictationCoordinator(
            settings: settings,
            pill: pill,
            environmentProvider: { [weak self] in
                try self?.configStore.loadEnvironment() ?? [:]
            }
        )
        coordinator.onPhaseChanged = { [weak self] phase in
            if phase != .idle { self?.lastError = nil }
            self?.menuBar.refresh()
        }
        coordinator.onDictated = { [weak self] text in
            self?.lastDictation = text
            self?.dictionaryWindow?.refreshLastDictation()
            self?.menuBar.refresh()
        }
        coordinator.onError = { [weak self] message in
            self?.lastError = message
            self?.menuBar.refresh()
        }
        return coordinator
    }()

    private lazy var hotkeyMonitor = HotkeyMonitor(
        onDown: { [weak self] time in self?.coordinator.hotkeyDown(at: time) },
        onUp: { [weak self] time in self?.coordinator.hotkeyUp(at: time) }
    )
    private lazy var menuBar = MenuBarController(owner: self)

    var statusText: String {
        if let lastError { return "Error: \(lastError)" }
        if !settings.enabled { return "LocalFlow is off" }
        if setupWindow?.isDownloading == true { return "Downloading models..." }
        if !missingModels.isEmpty { return "Finish setup to start dictating" }
        return "LocalFlow is ready"
    }

    private var environment: [String: String] {
        (try? configStore.loadEnvironment()) ?? [:]
    }

    private var missingModels: [ModelFile] {
        BundledServers.neededModels(settings, environment: environment).filter { !ModelStore.isInstalled($0) }
    }

    var dictationKeyName: String {
        HotkeyDefinition.displayName(settings.hotkey, capsLock: settings.mapCapsLock)
    }

    var launchAtLoginEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    init(configStore: ConfigStore) throws {
        self.configStore = configStore
        settings = try configStore.load()
        super.init()
    }

    func start() {
        DebugLog.write("LocalFlow started, accessibility trusted=\(AXIsProcessTrusted()) listenAccess=\(CGPreflightListenEventAccess())")
        _ = coordinator
        _ = menuBar
        hotkeyMonitor.isCapturing = { [weak self] in self?.coordinator.isCapturingAudio ?? false }
        hotkeyMonitor.onStopKey = { [weak self] in self?.coordinator.stopKeyPressed() }
        hotkeyMonitor.isBusy = { [weak self] in self?.coordinator.isBusy ?? false }
        hotkeyMonitor.onCancel = { [weak self] in self?.coordinator.cancel() }
        // A dictation already running keeps its key, so it can still be stopped.
        hotkeyMonitor.isPaused = { [weak self] in
            guard let self, !self.coordinator.isCapturingAudio else { return false }
            return self.setupWindow?.isRecordingShortcut ?? false
        }
        applyCapsLockMapping()
        applyHotkeyState()
        if BundledServers.isBundled && (!missingModels.isEmpty || !AXIsProcessTrusted()) {
            showSetup(nil)
        } else {
            promptForAccessibility()
            Task { _ = await AudioRecorder.requestPermission() }
        }
        startServers()
    }

    @objc func showSetup(_ sender: Any?) {
        openSetupWindow(keyOnly: false)
    }

    @objc func showDictationKey(_ sender: Any?) {
        openSetupWindow(keyOnly: true)
    }

    /// LocalFlow was opened again, or its Dock icon clicked. A window already open comes forward as it is.
    func reopen() {
        if let setupWindow, setupWindow.isVisible { setupWindow.bringToFront() } else { showSetup(nil) }
    }

    private func openSetupWindow(keyOnly: Bool) {
        if setupWindow == nil {
            setupWindow = SetupWindowController(owner: self, models: BundledServers.neededModels(settings, environment: environment))
        }
        setupWindow?.show(keyOnly: keyOnly)
    }

    @objc func showDictionary(_ sender: Any?) {
        if dictionaryWindow == nil { dictionaryWindow = DictionaryWindowController(owner: self) }
        dictionaryWindow?.show()
    }

    @objc func correctLastDictation(_ sender: Any?) {
        if dictionaryWindow == nil { dictionaryWindow = DictionaryWindowController(owner: self) }
        dictionaryWindow?.showCorrections()
    }

    func setDictionary(_ dictionary: DictionarySettings) {
        guard dictionary != settings.dictionary else { return }
        settings.dictionary = dictionary
        saveSettings()
        coordinator.updateDictionary(dictionary)
    }

    /// LocalFlow shows in the Dock while one of its windows is open, and leaves it when the last one closes.
    func windowClosed(_ window: NSWindow) {
        let othersOpen = NSApp.windows.contains { $0 !== window && $0.isVisible && $0.styleMask.contains(.titled) }
        if !othersOpen { NSApp.setActivationPolicy(.accessory) }
    }

    /// Called by the setup window when a download finishes.
    func modelsChanged() {
        startServers()
        menuBar.refresh()
    }

    func setDictationKey(capsLock: Bool) {
        setDictationKey(HotkeySettings(key: capsLock ? "f13" : "fn", modifiers: []), mapCapsLock: capsLock)
    }

    func setDictationKey(_ hotkey: HotkeySettings, mapCapsLock: Bool) {
        // Undo only our own Caps Lock mapping, made here or by setup.sh --caps-lock: clearing one LocalFlow never
        // made would wipe the user's.
        let wasMapped = settings.mapCapsLock
            || (settings.hotkey.key == "f13" && hotkey.key != "f13" && FileManager.default.fileExists(atPath: Self.capsLockAgent.path))
        settings.mapCapsLock = mapCapsLock
        settings.hotkey = hotkey
        saveSettings()
        coordinator.update(settings: settings)
        applyCapsLockMapping(clearWhenOff: wasMapped)
        applyHotkeyState()
        menuBar.refresh()
    }

    /// The login item setup.sh --caps-lock installs to map Caps Lock to F13.
    private static let capsLockAgent = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/LaunchAgents/com.localflow.capslock-f13.plist")

    private func startServers() {
        let settings = settings
        let environment = environment
        Task { await servers.startNeeded(settings: settings, environment: environment) }
    }

    /// Caps Lock (HID 0x39) becomes F13 (0x68) until logout; LocalFlow re-applies it at each launch.
    private func applyCapsLockMapping(clearWhenOff: Bool = false) {
        guard settings.mapCapsLock || clearWhenOff else { return }
        let mapping = settings.mapCapsLock
            ? #"{"UserKeyMapping":[{"HIDKeyboardModifierMappingSrc":0x700000039,"HIDKeyboardModifierMappingDst":0x700000068}]}"#
            : #"{"UserKeyMapping":[]}"#
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        process.arguments = ["property", "--set", mapping]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        if settings.mapCapsLock {
            // A moment later, so a Caps Lock press that picked this key in the setup window is over by then.
            process.terminationHandler = { _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { Self.switchCapsLockOff() }
            }
        }
        do {
            try process.run()
        } catch {
            DebugLog.write("hidutil failed: \(error.localizedDescription)")
        }
    }

    /// Once Caps Lock is the dictation key it cannot switch itself off any more: left on, it would keep every app in capitals.
    private nonisolated static func switchCapsLockOff() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
        defer { IOObjectRelease(service) }
        var connect: io_connect_t = 0
        var result = IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connect)
        if result == KERN_SUCCESS {
            result = IOHIDSetModifierLockState(connect, Int32(kIOHIDCapsLockState), false)
            IOServiceClose(connect)
        }
        if result != KERN_SUCCESS { DebugLog.write("could not switch Caps Lock off: \(result)") }
    }

    @objc func toggleEnabled(_ sender: Any?) {
        settings.enabled.toggle()
        lastError = nil
        saveSettings()
        coordinator.update(settings: settings)
        applyHotkeyState()
        menuBar.refresh()
    }

    @objc func toggleLaunchAtLogin(_ sender: Any?) {
        do {
            if launchAtLoginEnabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
            lastError = nil
        } catch {
            let message = "Launch at login: \(error.localizedDescription)"
            lastError = message
            pill.show(.error(message))
        }
        menuBar.refresh()
    }

    @objc func openSettingsFile(_ sender: Any?) {
        NSWorkspace.shared.open(configStore.settingsURL)
    }

    @objc func openEnvironmentFile(_ sender: Any?) {
        NSWorkspace.shared.open(configStore.environmentURL)
    }

    @objc func reloadSettings(_ sender: Any?) {
        do {
            settings = try configStore.load()
            lastError = nil
            coordinator.update(settings: settings)
            applyCapsLockMapping()
            applyHotkeyState()
            startServers()
        } catch {
            let message = "Settings: \(error.localizedDescription)"
            lastError = message
            pill.show(.error(message))
        }
        menuBar.refresh()
    }

    @objc func requestPermissions(_ sender: Any?) {
        promptForAccessibility()
        Task { _ = await AudioRecorder.requestPermission() }
    }

    @objc func checkForUpdates(_ sender: Any?) {
        UpdateChecker.check()
    }

    @objc func quit(_ sender: Any?) {
        shutdown()
        NSApplication.shared.terminate(nil)
    }

    func shutdown() {
        servers.stopAll()
        coordinator.cancel()
        hotkeyMonitor.stop()
    }

    private func applyHotkeyState() {
        hotkeyMonitor.stop()
        guard settings.enabled else { return }
        do {
            try hotkeyMonitor.start(settings: settings.hotkey)
            lastError = nil
        } catch {
            DebugLog.write("hotkey start failed: \(error.localizedDescription)")
            lastError = error.localizedDescription
            // While the setup window is open it already says what is missing; the pill would only alarm.
            if setupWindow?.isVisible != true { pill.show(.error(error.localizedDescription)) }
            retryHotkeyWhenTrusted()
        }
    }

    /// After a rebuild macOS drops Accessibility. Poll until it is granted again and start
    /// the hotkey then, so re-approving in System Settings is enough without a restart.
    private var trustRetryTimer: Timer?

    private func retryHotkeyWhenTrusted() {
        guard trustRetryTimer == nil else { return }
        trustRetryTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            guard AXIsProcessTrusted() else { return }
            timer.invalidate()
            MainActor.assumeIsolated {
                guard let self else { return }
                self.trustRetryTimer = nil
                DebugLog.write("accessibility granted; starting hotkey")
                self.applyHotkeyState()
                self.pill.hide()
                self.menuBar.refresh()
            }
        }
    }

    private func saveSettings() {
        do {
            try configStore.save(settings)
        } catch {
            let message = "Could not save settings: \(error.localizedDescription)"
            lastError = message
            pill.show(.error(message))
        }
    }

    private func promptForAccessibility() {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)
    }
}
