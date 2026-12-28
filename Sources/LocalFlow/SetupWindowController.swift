import AppKit
import ApplicationServices
import AVFoundation
import ServiceManagement

/// First-run window: downloads the models, walks through the three permissions,
/// and picks the dictation key. It can be reopened from the menu bar, whole or with only the key part.
@MainActor
final class SetupWindowController: NSObject, NSWindowDelegate {
    private unowned let owner: ApplicationController
    private let window: NSWindow
    private var models: [ModelFile]
    private var downloader: ModelDownloader?
    private var pollTimer: Timer?
    private var hasBeenShown = false
    private var micWasGranted = false
    private var axWasGranted = false
    private var permissionsKnown = false
    /// Opened from the menu's Dictation Key item: the models, permissions and login checkbox are hidden.
    private var keyOnly = false
    private var setupOnlyViews: [NSView] = []

    private var bars: [String: NSProgressIndicator] = [:]
    private var modelLabels: [String: NSTextField] = [:]
    private let downloadButton = NSButton(title: "Download", target: nil, action: nil)
    private let downloadError = NSTextField(wrappingLabelWithString: "")
    private let micStatus = NSTextField(labelWithString: "")
    private let axStatus = NSTextField(labelWithString: "")
    private let keyHeading = NSTextField(labelWithString: "")
    private let keyPopup = NSPopUpButton()
    private let keyNote = NSTextField(wrappingLabelWithString: "")
    private let recordButton = NSButton(title: "Record shortcut", target: nil, action: nil)
    private var recordMonitor: Any?
    private let axHint = NSTextField(wrappingLabelWithString: "")
    private let keyCap = NSTextField(labelWithString: "")
    private let keyCapBox = NSView()
    private let readyLabel = NSTextField(wrappingLabelWithString: "")
    private let loginCheck = NSButton(checkboxWithTitle: "Open LocalFlow when I log in", target: nil, action: nil)
    private let doneButton = NSButton(title: "Done", target: nil, action: nil)

    var isDownloading: Bool { downloader != nil }
    var isVisible: Bool { window.isVisible }
    /// True while a new shortcut is being recorded and this window has the keyboard, so the recorder gets the keys.
    /// In another app or another LocalFlow window, typing and the dictation key work as usual.
    var isRecordingShortcut: Bool { recordMonitor != nil && NSApp.isActive && window.isKeyWindow }

    init(owner: ApplicationController, models: [ModelFile]) {
        self.owner = owner
        self.models = models
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 600),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.delegate = self
        build()
    }

    /// While a model or a permission is missing no key works yet, so `keyOnly` still shows the whole window.
    func show(keyOnly wantsKeyOnly: Bool = false) {
        let keyOnly = wantsKeyOnly && isReady
        let layoutChanged = keyOnly != self.keyOnly || !hasBeenShown
        self.keyOnly = keyOnly
        window.title = keyOnly ? "Dictation Key" : "Set Up LocalFlow"
        keyHeading.stringValue = keyOnly ? "Pick your dictation key" : "3. Pick your dictation key"
        setupOnlyViews.forEach { $0.isHidden = keyOnly }
        // The key may have changed since the window was built, in an edited settings file for one.
        if recordMonitor == nil {
            keyPopup.selectItem(at: savedKeyRow)
            updateKeyNote()
        }
        refresh()
        if layoutChanged, let content = window.contentView {
            window.setContentSize(NSSize(width: 520, height: content.fittingSize.height))
            window.center()
            hasBeenShown = true
        }
        // A menu-bar app has no Dock icon, so a window behind System Settings is lost.
        // While this window is open, LocalFlow shows in the Dock and the app switcher.
        NSApp.setActivationPolicy(.regular)
        bringToFront()
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// Modifiers let go while another app was in front were never seen here.
    func windowDidBecomeKey(_ notification: Notification) {
        guard recordMonitor != nil else { return }
        gesture = ModifierGesture()
        showKeyCap(recording: true)
    }

    func windowWillClose(_ notification: Notification) {
        pollTimer?.invalidate()
        pollTimer = nil
        stopRecording()
        owner.windowClosed(window)
    }

    func bringToFront() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: layout

    private func build() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 22, right: 24)

        stack.addArrangedSubview(heading("1. Download the models"))
        let total = models.reduce(Int64(0)) { $0 + $1.size }
        stack.addArrangedSubview(body(models.isEmpty
            ? "LocalFlow is set to use your own speech and cleanup servers, so there is nothing to download."
            : String(format: "LocalFlow downloads %.1f GB once from Hugging Face. After that, dictation runs entirely on this Mac.", Double(total) / 1e9)))
        for model in models {
            let label = NSTextField(labelWithString: "")
            label.font = .systemFont(ofSize: 12)
            let bar = NSProgressIndicator()
            bar.isIndeterminate = false
            bar.minValue = 0
            bar.maxValue = 1
            bar.widthAnchor.constraint(equalToConstant: 472).isActive = true
            modelLabels[model.fileName] = label
            bars[model.fileName] = bar
            stack.addArrangedSubview(label)
            stack.addArrangedSubview(bar)
        }
        downloadButton.target = self
        downloadButton.action = #selector(startDownload)
        downloadButton.bezelStyle = .rounded
        downloadError.textColor = .systemRed
        downloadError.font = .systemFont(ofSize: 12)
        downloadError.preferredMaxLayoutWidth = 472
        if !models.isEmpty {
            stack.addArrangedSubview(downloadButton)
            stack.addArrangedSubview(downloadError)
        }

        stack.addArrangedSubview(spacer())
        stack.addArrangedSubview(heading("2. Allow LocalFlow"))
        stack.addArrangedSubview(permissionRow("Microphone", micStatus, "Allow", #selector(allowMicrophone)))
        stack.addArrangedSubview(permissionRow("Accessibility (to paste)", axStatus, "Open Settings", #selector(openAccessibility)))
        stack.addArrangedSubview(body("When you switch on Accessibility in System Settings, this window comes back on its own."))
        axHint.font = .systemFont(ofSize: 11)
        axHint.textColor = .secondaryLabelColor
        axHint.preferredMaxLayoutWidth = 472
        axHint.stringValue = "Already switched on but this still says Not yet? An older copy of LocalFlow holds that switch. In System Settings, select LocalFlow, click the minus button, then click Open Settings here again."
        stack.addArrangedSubview(axHint)

        stack.addArrangedSubview(spacer())
        setupOnlyViews = stack.arrangedSubviews + [loginCheck]
        keyHeading.font = .systemFont(ofSize: 14, weight: .semibold)
        stack.addArrangedSubview(keyHeading)
        keyPopup.addItems(withTitles: ["Caps Lock", "fn (Globe)", "Custom shortcut"])
        keyPopup.target = self
        keyPopup.action = #selector(keyChanged)
        recordButton.target = self
        recordButton.action = #selector(recordShortcut)
        recordButton.bezelStyle = .rounded
        keyCap.font = .systemFont(ofSize: 14, weight: .semibold)
        keyCap.translatesAutoresizingMaskIntoConstraints = false
        keyCapBox.wantsLayer = true
        keyCapBox.layer?.cornerRadius = 6
        keyCapBox.layer?.borderWidth = 1.5
        keyCapBox.addSubview(keyCap)
        let keyCapWidth = keyCapBox.widthAnchor.constraint(equalToConstant: 124)
        keyCapWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            keyCapWidth,
            keyCapBox.widthAnchor.constraint(greaterThanOrEqualTo: keyCap.widthAnchor, constant: 20),
            keyCapBox.heightAnchor.constraint(equalToConstant: 26),
            keyCap.centerXAnchor.constraint(equalTo: keyCapBox.centerXAnchor),
            keyCap.centerYAnchor.constraint(equalTo: keyCapBox.centerYAnchor),
        ])
        let keyRow = NSStackView(views: [keyPopup, keyCapBox, recordButton])
        keyRow.orientation = .horizontal
        keyRow.spacing = 8
        stack.addArrangedSubview(keyRow)
        keyNote.font = .systemFont(ofSize: 11)
        keyNote.textColor = .secondaryLabelColor
        keyNote.preferredMaxLayoutWidth = 472
        stack.addArrangedSubview(keyNote)
        stack.addArrangedSubview(body("Tap the key, talk, then tap it again or press Return. The cleaned-up text is pasted where you are typing."))

        stack.addArrangedSubview(spacer())
        loginCheck.state = .on
        stack.addArrangedSubview(loginCheck)
        doneButton.target = self
        doneButton.action = #selector(done)
        doneButton.bezelStyle = .rounded
        doneButton.keyEquivalent = "\r"
        readyLabel.font = .systemFont(ofSize: 13, weight: .medium)
        readyLabel.preferredMaxLayoutWidth = 472
        stack.addArrangedSubview(readyLabel)
        stack.addArrangedSubview(doneButton)

        window.contentView = stack
    }

    private func heading(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        return label
    }

    private func body(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        label.preferredMaxLayoutWidth = 472
        return label
    }

    private func spacer() -> NSView {
        let view = NSView()
        view.heightAnchor.constraint(equalToConstant: 4).isActive = true
        return view
    }

    private func permissionRow(_ title: String, _ status: NSTextField, _ buttonTitle: String, _ action: Selector) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12)
        label.widthAnchor.constraint(equalToConstant: 220).isActive = true
        status.font = .systemFont(ofSize: 12, weight: .medium)
        status.widthAnchor.constraint(equalToConstant: 110).isActive = true
        let button = NSButton(title: buttonTitle, target: self, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .small
        let row = NSStackView(views: [label, status, button])
        row.orientation = .horizontal
        row.spacing = 8
        return row
    }

    // MARK: state

    /// Everything but the key is done: the models are here and both permissions are on.
    private var isReady: Bool {
        models.allSatisfy(ModelStore.isInstalled) && AXIsProcessTrusted()
            && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    private func refresh() {
        for model in models {
            let installed = ModelStore.isInstalled(model)
            let mb = Double(model.size) / 1e6
            let sizeText = mb > 1000 ? String(format: "%.1f GB", mb / 1000) : String(format: "%.0f MB", mb)
            if installed {
                modelLabels[model.fileName]?.stringValue = "\(model.title), \(sizeText): ready"
                bars[model.fileName]?.doubleValue = 1
            } else if !isDownloading {
                modelLabels[model.fileName]?.stringValue = "\(model.title), \(sizeText)"
            }
        }
        let allModels = models.allSatisfy(ModelStore.isInstalled)
        downloadButton.isHidden = allModels
        downloadButton.isEnabled = !isDownloading

        let mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let ax = AXIsProcessTrusted()
        set(micStatus, mic)
        set(axStatus, ax)
        axHint.isHidden = ax
        // A permission just turned on in System Settings: come back to the front.
        if permissionsKnown, window.isVisible, (ax && !axWasGranted) || (mic && !micWasGranted) {
            DebugLog.write("setup: permission granted (microphone=\(mic) accessibility=\(ax)); bringing setup to front")
            bringToFront()
        }
        permissionsKnown = true
        micWasGranted = mic
        axWasGranted = ax
        doneButton.isEnabled = allModels && mic && ax
        if !allModels {
            setReady(false, "Not ready yet: download the models above.")
        } else if !mic || !ax {
            setReady(false, "Not ready yet: allow \(!mic && !ax ? "the Microphone and Accessibility" : !mic ? "the Microphone" : "Accessibility") above.")
        } else if recordMonitor != nil {
            setReady(false, "Recording your shortcut: press it now.")
        } else {
            setReady(true, "Ready. Press \(keyName) in any app, talk, and press it again.")
        }
    }

    private func setReady(_ ready: Bool, _ text: String) {
        readyLabel.stringValue = text
        readyLabel.textColor = ready ? .systemGreen : .systemOrange
    }

    /// While recording, `held` is what is down right now, so a press shows the moment it is made.
    private func showKeyCap(recording: Bool, held: String = "") {
        keyCap.stringValue = !recording ? keyName : held.isEmpty ? "Press keys…" : held
        keyCap.textColor = recording ? .systemOrange : .labelColor
        keyCapBox.layer?.borderColor = (recording ? NSColor.systemOrange : NSColor.separatorColor).cgColor
        keyCapBox.layer?.backgroundColor = (recording ? NSColor.systemOrange.withAlphaComponent(0.08) : NSColor.controlBackgroundColor).cgColor
    }

    private func set(_ field: NSTextField, _ granted: Bool) {
        field.stringValue = granted ? "Allowed" : "Not yet"
        field.textColor = granted ? .systemGreen : .secondaryLabelColor
    }

    private var keyName: String { owner.dictationKeyName }

    /// The popup row of the saved key: Caps Lock, fn, or a custom shortcut.
    private var savedKeyRow: Int {
        let hotkey = owner.settings.hotkey
        if hotkey.key == "fn" { return 1 }
        return owner.settings.mapCapsLock && hotkey.key == "f13" && hotkey.modifiers.isEmpty ? 0 : 2
    }

    private func updateKeyNote() {
        recordButton.isHidden = keyPopup.indexOfSelectedItem != 2
        keyNote.textColor = .secondaryLabelColor
        showKeyCap(recording: false)
        refresh()
        switch keyPopup.indexOfSelectedItem {
        case 0:
            keyNote.stringValue = "Caps Lock stops working as Caps Lock while LocalFlow is running."
        case 1:
            keyNote.stringValue = "Also set System Settings > Keyboard > \"Press 🌐 key to\" to Do Nothing. Some keyboards (many Keychron and Logitech) never send fn to macOS: use Caps Lock there."
        default:
            keyNote.stringValue = savedKeyRow == 2
                ? "Saved: \(keyName) is your dictation key. Click Record shortcut to change it."
                    + (owner.settings.hotkey.key.hasPrefix("left_command") || owner.settings.hotkey.key.hasPrefix("left_control")
                        ? " \(keyName) is part of everyday shortcuts like ⌘C, so a right-hand key such as Right ⌥ works better." : "")
                    + (owner.settings.hotkey.key.isEmpty ? " Other shortcuts that start with \(keyName) still work." : "")
                : "Click Record shortcut, then press \(Self.keyExamples). A key used on its own stops doing its normal job while LocalFlow runs."
        }
    }

    private static let keyExamples = "a combination such as ⌥ Space, modifiers together such as ⌃⇧, or one modifier on its own such as Right ⌥"

    // MARK: actions

    @objc private func startDownload() {
        downloadError.stringValue = ""
        do {
            try ModelDownloader.checkSpace(for: models)
        } catch {
            downloadError.stringValue = error.localizedDescription
            return
        }
        let pending = models.filter { !ModelStore.isInstalled($0) }
        Task { @MainActor in
            for model in pending {
                let label = modelLabels[model.fileName]
                let bar = bars[model.fileName]
                let downloader = ModelDownloader { fraction in
                    DispatchQueue.main.async {
                        bar?.doubleValue = fraction
                        label?.stringValue = "\(model.title): downloading \(Int(fraction * 100))%"
                    }
                }
                self.downloader = downloader
                refresh()
                do {
                    try await downloader.download(model)
                    label?.stringValue = "\(model.title): checking"
                } catch {
                    self.downloader = nil
                    downloadError.stringValue = error.localizedDescription
                    DebugLog.write("model download failed: \(model.fileName): \(error.localizedDescription)")
                    refresh()
                    return
                }
            }
            self.downloader = nil
            refresh()
            owner.modelsChanged()
        }
    }

    @objc private func allowMicrophone() {
        Task { _ = await AudioRecorder.requestPermission() }
    }

    @objc private func openAccessibility() {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc private func keyChanged() {
        stopRecording()
        if keyPopup.indexOfSelectedItem < 2 {
            owner.setDictationKey(capsLock: keyPopup.indexOfSelectedItem == 0)
        }
        updateKeyNote()
        if keyPopup.indexOfSelectedItem == 2 { recordShortcut() }
    }

    /// The modifiers being pressed while recording.
    private var gesture = ModifierGesture()

    @objc private func recordShortcut() {
        if recordMonitor != nil {   // the button reads Cancel while recording
            stopRecording()
            updateKeyNote()
            return
        }
        stopRecording()
        recordButton.title = "Cancel"
        gesture = ModifierGesture()
        showKeyCap(recording: true)
        keyNote.textColor = .secondaryLabelColor
        keyNote.stringValue = "Press the keys now: \(Self.keyExamples). Escape cancels."
        bringToFront()
        DebugLog.write("shortcut recorder: listening (app active=\(NSApp.isActive) window key=\(window.isKeyWindow))")
        recordMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            let taken = MainActor.assumeIsolated {
                guard let self, self.isRecordingShortcut else { return false }
                self.recorderSaw(event)
                return true
            }
            return taken ? nil : event
        }
        refresh()
    }

    private func recorderSaw(_ event: NSEvent) {
        if event.type == .keyDown && event.isARepeat { return }   // a refused key still held down
        let code = CGKeyCode(event.keyCode)
        let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
        let modifiers = HotkeyDefinition.modifierNames(flags)
        DebugLog.write("shortcut recorder: \(event.type == .keyDown ? "keyDown" : "flagsChanged") code=\(code) modifiers=\(modifiers)")
        if event.type == .keyDown {
            gesture.spoil()
            recorded(code, modifiers)
        } else if code == 57 {   // Caps Lock, when it is not the dictation key yet
            save(HotkeySettings(key: "f13", modifiers: modifiers), mapCapsLock: true)
        } else {
            let wasSpoiled = gesture.isSpoiled
            let letGo = gesture.modifierChanged(code, flags: flags, otherInput: HotkeyMonitor.keyPressCount())
            showKeyCap(recording: true, held: HotkeyDefinition.symbols(gesture.held))
            if letGo, let hotkey = HotkeyDefinition.settings(for: gesture) {
                save(hotkey, mapCapsLock: false)
            } else if letGo {
                refuse("LocalFlow can't use those keys together.")
            } else if gesture.isSpoiled && !wasSpoiled {
                refuse("That one never reached LocalFlow: macOS keeps some shortcuts, such as ⌘ Space, for itself.")
            }
        }
    }

    private func recorded(_ code: CGKeyCode, _ modifiers: [String]) {
        if code == 53 {   // Escape
            stopRecording()
            updateKeyNote()
            return
        }
        guard let name = HotkeyDefinition.keyName(for: code) else {
            refuse("LocalFlow can't use that key. A letter, number, Space or arrow with ⌘ ⌥ ⌃ or ⇧ works.")
            return
        }
        let hotkey = HotkeySettings(key: name, modifiers: modifiers)
        guard (try? HotkeyDefinition(settings: hotkey)) != nil else {
            refuse("Add ⌘, ⌥, ⌃ or ⇧ to that key, so normal typing still works.")
            return
        }
        // Caps Lock reaches LocalFlow as F13 while the Caps Lock mapping is on: that press means Caps Lock,
        // alone or with modifiers, and it only keeps arriving while the mapping stays on.
        save(hotkey, mapCapsLock: name == "f13" && owner.settings.mapCapsLock)
    }

    private func save(_ hotkey: HotkeySettings, mapCapsLock: Bool) {
        stopRecording()
        owner.setDictationKey(hotkey, mapCapsLock: mapCapsLock)
        DebugLog.write("shortcut recorder: saved \(hotkey.key) \(hotkey.modifiers)")
        keyPopup.selectItem(at: savedKeyRow)
        updateKeyNote()
    }

    /// Says why that press cannot be the dictation key, and goes on listening: the next press counts.
    private func refuse(_ reason: String) {
        DebugLog.write("shortcut recorder: refused: \(reason)")
        NSSound.beep()
        keyNote.textColor = .systemRed
        keyNote.stringValue = reason + " Press something else, or Escape to cancel."
    }

    private func stopRecording() {
        if let recordMonitor { NSEvent.removeMonitor(recordMonitor) }
        recordMonitor = nil
        recordButton.title = "Record shortcut"
    }

    @objc private func done() {
        if keyOnly { window.close(); return }
        if loginCheck.state == .on, SMAppService.mainApp.status != .enabled {
            try? SMAppService.mainApp.register()
        }
        window.close()
        let alert = NSAlert()
        alert.messageText = "LocalFlow is ready"
        alert.informativeText = "It lives in the menu bar at the top right of your screen (the waveform icon), not in the Dock. Press \(keyName) in any app, talk, and press it again. To change settings later, open LocalFlow again or click the menu-bar icon."
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
