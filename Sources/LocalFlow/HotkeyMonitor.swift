import AppKit
import CoreGraphics
import Foundation

enum HotkeyError: LocalizedError {
    case unsupportedKey(String)
    case unsupportedModifier(String)
    case modifierRequired
    case twoModifiersRequired
    case eventTapUnavailable

    var errorDescription: String? {
        switch self {
        case .unsupportedKey(let key):
            return "Unsupported hotkey key \"\(key)\". See README.md for supported names."
        case .unsupportedModifier(let modifier):
            return "Unsupported hotkey modifier \"\(modifier)\"."
        case .modifierRequired:
            return "Non-fn hotkeys require at least one modifier so normal typing is not swallowed."
        case .twoModifiersRequired:
            return "A hotkey without a key needs at least two modifiers."
        case .eventTapUnavailable:
            return "The global hotkey could not start. Grant LocalFlow Accessibility permission, then reload settings."
        }
    }
}

struct HotkeyDefinition {
    let keyCode: CGKeyCode
    let requiredFlags: CGEventFlags
    /// For a key that is itself a modifier (fn, Right ⌥...): the flag it sets while held.
    let soloFlag: CGEventFlags?
    /// Modifiers pressed together with no other key, such as ⌃⇧: `requiredFlags` says which, and there is no key code.
    let isModifiersOnly: Bool
    var isFunctionKey: Bool { keyCode == 63 && soloFlag != nil }

    /// Modifier keys that work as a dictation key on their own, by name: key code and flag.
    static let soloModifierKeys: [String: (CGKeyCode, CGEventFlags)] = [
        "right_option": (61, .maskAlternate), "left_option": (58, .maskAlternate),
        "right_command": (54, .maskCommand), "left_command": (55, .maskCommand),
        "right_control": (62, .maskControl), "left_control": (59, .maskControl),
        "right_shift": (60, .maskShift), "left_shift": (56, .maskShift),
    ]

    /// Settings name, symbol and flag of each modifier, in the order macOS writes them.
    private static let modifiers: [(name: String, symbol: String, flag: CGEventFlags)] = [
        ("control", "⌃", .maskControl), ("option", "⌥", .maskAlternate), ("shift", "⇧", .maskShift), ("command", "⌘", .maskCommand),
    ]

    init(settings: HotkeySettings) throws {
        let normalizedKey = settings.key.lowercased()
        isModifiersOnly = normalizedKey.isEmpty
        if normalizedKey == "fn" || normalizedKey == "function" {
            keyCode = 63
            requiredFlags = []
            soloFlag = .maskSecondaryFn
            return
        }
        if let (code, flag) = Self.soloModifierKeys[normalizedKey], settings.modifiers.isEmpty {
            keyCode = code
            requiredFlags = []
            soloFlag = flag
            return
        }
        let flags = try Self.flags(settings.modifiers)
        if normalizedKey.isEmpty {
            guard Self.modifierNames(flags).count > 1 else { throw HotkeyError.twoModifiersRequired }
            keyCode = .max
            requiredFlags = flags
            soloFlag = nil
            return
        }

        guard let code = Self.keyCodes[normalizedKey] else {
            throw HotkeyError.unsupportedKey(settings.key)
        }
        guard !flags.isEmpty || Self.standaloneKeys.contains(normalizedKey) else {
            throw HotkeyError.modifierRequired
        }
        keyCode = code
        requiredFlags = flags
        soloFlag = nil
    }

    private static func flags(_ names: [String]) throws -> CGEventFlags {
        var flags: CGEventFlags = []
        for name in names {
            switch name.lowercased() {
            case "command", "cmd": flags.insert(.maskCommand)
            case "control", "ctrl": flags.insert(.maskControl)
            case "option", "alt": flags.insert(.maskAlternate)
            case "shift": flags.insert(.maskShift)
            default: throw HotkeyError.unsupportedModifier(name)
            }
        }
        return flags
    }

    func matchesKeyDown(type: CGEventType, event: CGEvent) -> Bool {
        if let soloFlag {
            return type == .flagsChanged
                && event.getIntegerValueField(.keyboardEventKeycode) == Int64(keyCode)
                && event.flags.contains(soloFlag)
        }
        guard type == .keyDown,
              event.getIntegerValueField(.keyboardEventKeycode) == Int64(keyCode) else { return false }
        return relevantFlags(event.flags) == requiredFlags
    }

    func matchesKeyUp(type: CGEventType, event: CGEvent) -> Bool {
        if let soloFlag {
            return type == .flagsChanged
                && event.getIntegerValueField(.keyboardEventKeycode) == Int64(keyCode)
                && !event.flags.contains(soloFlag)
        }
        return type == .keyUp && event.getIntegerValueField(.keyboardEventKeycode) == Int64(keyCode)
    }

    private func relevantFlags(_ flags: CGEventFlags) -> CGEventFlags {
        flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
    }

    private static let keyCodes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7,
        "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
        "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22,
        "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29,
        "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "return": 36,
        "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43,
        "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49,
        "backspace": 51,
        "f13": 105, "f14": 107, "f15": 113, "f16": 106,
        "f17": 64, "f18": 79, "f19": 80, "f20": 90,
        "left": 123, "right": 124,
        "down": 125, "up": 126
    ]

    private static let standaloneKeys: Set<String> = [
        "f13", "f14", "f15", "f16", "f17", "f18", "f19", "f20"
    ]
}

extension HotkeyDefinition {
    /// The settings name of a key code, for recording a custom shortcut.
    static func keyName(for code: CGKeyCode) -> String? {
        keyCodes.first { $0.value == code }?.key
    }

    /// The settings name of a modifier key pressed on its own, such as "right_option".
    static func soloModifierName(for code: CGKeyCode) -> String? {
        soloModifierKeys.first { $0.value.0 == code }?.key
    }

    /// The settings names of the modifiers in some flags, and how they read in the UI, such as "⌃⇧".
    static func modifierNames(_ flags: CGEventFlags) -> [String] { modifiers.filter { flags.contains($0.flag) }.map(\.name) }
    static func symbols(_ flags: CGEventFlags) -> String { modifiers.filter { flags.contains($0.flag) }.map(\.symbol).joined() }

    /// The dictation key for modifiers pressed and let go with nothing else: one on its own, or several together.
    /// Nil for what cannot be one: fn together with another modifier, or the left and right key of the same one.
    static func settings(for gesture: ModifierGesture) -> HotkeySettings? {
        if gesture.codes.count == 1, let code = gesture.codes.first {
            return code == 63 ? HotkeySettings(key: "fn") : soloModifierName(for: code).map { HotkeySettings(key: $0) }
        }
        let names = modifierNames(gesture.flags)
        return names.count > 1 && !gesture.flags.contains(.maskSecondaryFn) ? HotkeySettings(key: "", modifiers: names) : nil
    }

    /// How a shortcut reads in the UI, such as "⌥ Space" or "Caps Lock".
    static func displayName(_ settings: HotkeySettings, capsLock: Bool) -> String {
        if capsLock && settings.key == "f13" && settings.modifiers.isEmpty { return "Caps Lock" }
        if settings.key == "fn" { return "fn" }
        let solo: [String: String] = [
            "right_option": "Right ⌥", "left_option": "Left ⌥", "right_command": "Right ⌘", "left_command": "Left ⌘",
            "right_control": "Right ⌃", "left_control": "Left ⌃", "right_shift": "Right ⇧", "left_shift": "Left ⇧",
        ]
        if let name = solo[settings.key], settings.modifiers.isEmpty { return name }
        let mods = symbols((try? flags(settings.modifiers)) ?? [])
        if settings.key.isEmpty { return mods }
        let key = capsLock && settings.key == "f13" ? "Caps Lock" : (settings.key.count == 1 ? settings.key.uppercased() : settings.key.capitalized)
        return mods.isEmpty ? key : "\(mods) \(key)"
    }
}

/// Modifiers pressed and let go with nothing else in between: ⌃⇧ together, or Right ⌥ on its own. The shortcut
/// recorder and the dictation key both read presses through this, so a shortcut that records also works.
struct ModifierGesture {
    /// Down right now.
    private(set) var held: CGEventFlags = []
    /// Down at any point since the first one went down, and the keys that did it.
    private(set) var flags: CGEventFlags = []
    private(set) var codes: Set<CGKeyCode> = []
    /// True once a key or a click made the modifiers part of something else, such as ⇧⌘4 or a ⇧-click.
    private(set) var isSpoiled = false
    private var otherInput: UInt32 = 0

    /// Takes one modifier key going down or up. True when that let go of the last one and nothing else was pressed.
    /// `otherInput` is a running count of what else was pressed, such as `HotkeyMonitor.otherInputCount()`.
    mutating func modifierChanged(_ code: CGKeyCode, flags now: CGEventFlags, otherInput count: UInt32) -> Bool {
        let now = now.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn])
        let own: CGEventFlags? = code == 63 ? .maskSecondaryFn : HotkeyDefinition.soloModifierKeys.values.first { $0.0 == code }?.1
        // The only one down is the first of a new press, even if the end of the last press was never seen
        // (⌘ Tab to another app lets go of ⌘ there).
        if held.isEmpty || now == own {
            self = ModifierGesture()
            otherInput = count
        }
        held = now
        flags.formUnion(now)
        codes.insert(code)
        noticeOtherInput(count)
        return held.isEmpty && !flags.isEmpty && !isSpoiled
    }

    mutating func noticeOtherInput(_ count: UInt32) { if count != otherInput { isSpoiled = true } }
    mutating func spoil() { isSpoiled = true }
}

final class HotkeyMonitor {
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    /// Not private, like `handle`, so the self-tests can feed events in without a tap.
    var definition: HotkeyDefinition?
    private var keyIsDown = false
    private var otherKeyEvents = 0
    private let onDown: (TimeInterval) -> Void
    private let onUp: (TimeInterval) -> Void
    /// While a recording is running, a bare Return (or keypad Enter) stops it, like a second hotkey tap.
    /// The key is swallowed so it never submits the half-written message.
    var isCapturing: () -> Bool = { false }
    var onStopKey: () -> Void = {}
    private var swallowStopKeyUp = false
    /// While a dictation is recording or transcribing, Escape cancels it and is swallowed. It is read in this
    /// tap, which needs only Accessibility: the NSEvent monitor it replaced needed Input Monitoring, which
    /// LocalFlow stopped requesting in 0.2.2, so Escape had silently stopped working.
    var isBusy: () -> Bool = { false }
    /// Escape, or modifiers held for push-to-talk that turned out to begin a shortcut.
    var onCancel: () -> Void = {}
    private var swallowEscapeKeyUp = false
    /// While a new dictation key is being recorded, every key goes to the recorder, the current
    /// dictation key included: taking it here started a dictation instead.
    var isPaused: () -> Bool = { false }

    /// A dictation key made of modifiers only, such as ⌃⇧, is also how other shortcuts begin (⌃⇧ Tab). So its presses
    /// always reach the app in front too, and it counts only when nothing else is pressed: as a tap when it is let go,
    /// or as push-to-talk once it has been held for `holdDelay`.
    private var gesture = ModifierGesture()
    private var holdTimer: DispatchWorkItem?
    /// When holding the modifiers started push-to-talk.
    private var holdingSince: TimeInterval?
    static let holdDelay: TimeInterval = 0.35
    /// A key or click this soon after push-to-talk started means the modifiers were for a shortcut, so that
    /// recording is dropped. Later than this it is a slip, and the dictation is kept.
    static let shortcutWindow: TimeInterval = 1
    var otherInput: () -> UInt32 = HotkeyMonitor.otherInputCount

    /// How many keys have been pressed on this Mac, modifiers not counted. Two readings that differ mean a key was
    /// pressed in between, also when LocalFlow never sees it because macOS keeps that shortcut for itself.
    static func keyPressCount() -> UInt32 { CGEventSource.counterForEventType(.hidSystemState, eventType: .keyDown) }

    /// The same for keys, clicks and drags together.
    static func otherInputCount() -> UInt32 {
        [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged].reduce(keyPressCount()) {
            $0 &+ CGEventSource.counterForEventType(.hidSystemState, eventType: $1)
        }
    }

    /// Volume and brightness keys arrive as this event type and never as key presses.
    static let systemDefined = UInt32(NSEvent.EventType.systemDefined.rawValue)

    static let escapeKeyCode: Int64 = 53

    /// True for the Escape press that should cancel a dictation: a fresh key-down (not auto-repeat) while busy.
    static func escapeCancels(type: CGEventType, keyCode: Int64, isRepeat: Bool, busy: Bool) -> Bool {
        type == .keyDown && keyCode == escapeKeyCode && !isRepeat && busy
    }

    /// When the key actually moved, in seconds since boot (the clock `systemUptime` reads).
    /// Timing a press by when the tap HANDLES it misread a quick tap as a hold: the first recording after
    /// launch blocks the main thread for about a second, the key-up waits behind it, and the tap stopped
    /// the dictation at once with no audio.
    static func pressTime(of event: CGEvent) -> TimeInterval {
        eventSeconds(timestamp: event.timestamp, machNow: mach_absolute_time(),
                     uptimeNanosNow: clock_gettime_nsec_np(CLOCK_UPTIME_RAW),
                     fallback: ProcessInfo.processInfo.systemUptime)
    }

    /// A CGEvent timestamp is nanoseconds on Intel and mach ticks on Apple silicon; whichever clock it sits
    /// closer to now says which. Zero or a time in the future falls back to now.
    static func eventSeconds(timestamp: UInt64, machNow: UInt64, uptimeNanosNow: UInt64, fallback: TimeInterval) -> TimeInterval {
        guard timestamp > 0 else { return fallback }
        let nanos: UInt64
        if timestamp.distance(to: machNow).magnitude < timestamp.distance(to: uptimeNanosNow).magnitude {
            guard timestamp <= machNow else { return fallback }
            var timebase = mach_timebase_info_data_t()
            mach_timebase_info(&timebase)
            nanos = timestamp / UInt64(timebase.denom) * UInt64(timebase.numer)
        } else {
            guard timestamp <= uptimeNanosNow else { return fallback }
            nanos = timestamp
        }
        return min(TimeInterval(nanos) / 1_000_000_000, fallback)
    }

    init(onDown: @escaping (TimeInterval) -> Void, onUp: @escaping (TimeInterval) -> Void) {
        self.onDown = onDown
        self.onUp = onUp
    }

    deinit { stop() }

    func start(settings: HotkeySettings) throws {
        stop()
        let definition = try HotkeyDefinition(settings: settings)
        self.definition = definition
        var mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
            | CGEventMask(1 << CGEventType.keyUp.rawValue)
            | CGEventMask(1 << CGEventType.flagsChanged.rawValue)
        if definition.isModifiersOnly { mask |= CGEventMask(1 << Self.systemDefined) }
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(context).takeUnretainedValue()
            return monitor.handle(type: type, event: event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            self.definition = nil
            throw HotkeyError.eventTapUnavailable
        }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            self.definition = nil
            throw HotkeyError.eventTapUnavailable
        }
        DebugLog.write("hotkey tap started key=\(settings.key) modifiers=\(settings.modifiers) trusted=\(AXIsProcessTrusted())")
        eventTap = tap
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func stop() {
        keyIsDown = false
        forgetModifiers()
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let eventTap { CFMachPortInvalidate(eventTap) }
        runLoopSource = nil
        eventTap = nil
        definition = nil
    }

    func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            DebugLog.write("hotkey tap disabled by system (type=\(type.rawValue)); re-enabling")
            if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard let definition else { return Unmanaged.passUnretained(event) }
        if isPaused() {
            keyIsDown = false
            forgetModifiers()
            return Unmanaged.passUnretained(event)
        }
        if type.rawValue == Self.systemDefined {
            // ⌥⇧ with a volume key is a shortcut, not a tap of ⌥⇧. Subtype 8 is a media key.
            if definition.isModifiersOnly, NSEvent(cgEvent: event)?.subtype.rawValue == 8 {
                handleModifiersOnly(definition.requiredFlags, type: .keyDown, event: event)
            }
            return Unmanaged.passUnretained(event)
        }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if code == Self.escapeKeyCode {
            if Self.escapeCancels(type: type, keyCode: code, isRepeat: isRepeat, busy: isBusy()) {
                swallowEscapeKeyUp = true
                DebugLog.write("escape pressed during dictation; cancelling")
                onCancel()
                return nil
            }
            if type == .keyUp && swallowEscapeKeyUp {
                swallowEscapeKeyUp = false
                return nil
            }
        }
        if code == 36 || code == 76 {
            let modifiers = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
            if type == .keyDown && modifiers.isEmpty && isCapturing() {
                swallowStopKeyUp = true
                DebugLog.write("return pressed while recording; stopping")
                onStopKey()
                return nil
            }
            if type == .keyUp && swallowStopKeyUp {
                swallowStopKeyUp = false
                return nil
            }
        }
        otherKeyEvents += 1
        if [57, 63, 105, 106, 107, 113].contains(code) {
            DebugLog.write("key event type=\(type.rawValue) code=\(code) flags=\(String(event.flags.rawValue, radix: 16)) otherEventsSinceLast=\(otherKeyEvents - 1)")
            otherKeyEvents = 0
        }

        if definition.isModifiersOnly {
            handleModifiersOnly(definition.requiredFlags, type: type, event: event)
            return Unmanaged.passUnretained(event)
        }
        if definition.matchesKeyDown(type: type, event: event) {
            // A shortcut still held down from recording it arrives here as a repeat: that is not a new press.
            if !keyIsDown && !isRepeat {
                keyIsDown = true
                onDown(Self.pressTime(of: event))
            }
            return nil
        }
        if keyIsDown && definition.matchesKeyUp(type: type, event: event) {
            keyIsDown = false
            onUp(Self.pressTime(of: event))
            return nil
        }
        return Unmanaged.passUnretained(event)
    }

    private func handleModifiersOnly(_ wanted: CGEventFlags, type: CGEventType, event: CGEvent) {
        let now = Self.pressTime(of: event)
        var letGo = false
        switch type {
        case .flagsChanged:
            let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
            letGo = gesture.modifierChanged(code, flags: event.flags, otherInput: otherInput())
        case .keyDown: gesture.spoil()
        default: return
        }
        holdTimer?.cancel()

        if let since = holdingSince {
            let isShortcut = gesture.isSpoiled || gesture.flags != wanted
            if isShortcut && now - since < Self.shortcutWindow {
                DebugLog.write("hotkey was the start of another shortcut; cancelling")
                holdingSince = nil
                onCancel()
            } else if gesture.held != wanted {
                forgetModifiers()   // letting go of the rest is not a tap
                onUp(now)
            }
            return
        }
        guard gesture.flags == wanted else { return }
        if letGo {
            onDown(now)
            onUp(now)
        } else if type == .flagsChanged && gesture.held.isEmpty {
            DebugLog.write("hotkey ignored: a key or click came with it")
        } else if gesture.held == wanted && !gesture.isSpoiled && !isBusy() {
            // While a dictation records or is transcribed, holding does nothing: ⇧⌘4 pressed slowly must not end or lose it.
            startHoldTimer()
        }
    }

    private func startHoldTimer() {
        let timer = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.gesture.noticeOtherInput(self.otherInput())
            guard !self.gesture.isSpoiled, !self.isBusy() else { return }
            let now = ProcessInfo.processInfo.systemUptime
            self.holdingSince = now
            self.onDown(now)
        }
        holdTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdDelay, execute: timer)
    }

    private func forgetModifiers() {
        holdTimer?.cancel()
        holdingSince = nil
        gesture = ModifierGesture()
    }
}
