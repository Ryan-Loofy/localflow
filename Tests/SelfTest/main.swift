import AppKit
import Darwin
import AVFoundation
import Foundation

private var failureCount = 0

private func expect(_ condition: @autoclosure () -> Bool, _ description: String) {
    if condition() {
        print("PASS  \(description)")
    } else {
        failureCount += 1
        fputs("FAIL  \(description)\n", stderr)
    }
}

do {
    var machine = DictationStateMachine(doubleTapWindow: 0.35)
    expect(machine.hotkeyDown(at: 10) == [.beginRecording, .showMode(.held)], "hold begins recording")
    expect(machine.hotkeyUp(at: 10.5) == [.finishAndTranscribe], "long hold stops on release")
    expect(machine.phase == .transcribing, "release enters transcription")
}

do {
    var machine = DictationStateMachine(doubleTapWindow: 0.35)
    _ = machine.hotkeyDown(at: 10)
    _ = machine.hotkeyUp(at: 10.08)
    expect(
        machine.hotkeyDown(at: 10.2) == [.cancelSecondTapTimeout, .showMode(.handsFree)],
        "double-tap enters hands-free mode"
    )
    expect(machine.hotkeyUp(at: 10.25).isEmpty, "second release keeps recording")
    expect(
        machine.hotkeyDown(at: 12) == [.cancelSecondTapTimeout, .finishAndTranscribe],
        "third tap stops hands-free mode"
    )
}

do {
    var machine = DictationStateMachine(doubleTapWindow: 0.35)
    _ = machine.hotkeyDown(at: 0)
    expect(machine.cancel() == [.cancelEverything], "Escape produces cancellation")
    expect(machine.phase == .idle, "cancellation returns to idle")
}

do {
    var machine = DictationStateMachine(doubleTapWindow: 0.35)
    _ = machine.hotkeyDown(at: 0)
    expect(
        machine.forceStop() == [.cancelSecondTapTimeout, .finishAndTranscribe],
        "maximum duration forces transcription"
    )
}

do {
    let parsed = EnvFile.parse("""
    # ignored
    export LLM_API_KEY="secret"
    LLM_MODEL='local model'
    EMPTY=
    """)
    expect(parsed["LLM_API_KEY"] == "secret", ".env parses exported quoted values")
    expect(parsed["LLM_MODEL"] == "local model", ".env parses single quotes")
    expect(parsed["EMPTY"] == "", ".env preserves empty values")
}

do {
    let expanded = TranscriptCleaner.chatCompletionsURL(from: "http://127.0.0.1:8080/v1")?.absoluteString
    let unchanged = TranscriptCleaner.chatCompletionsURL(
        from: "https://example.com/v1/chat/completions"
    )?.absoluteString
    expect(expanded == "http://127.0.0.1:8080/v1/chat/completions", "LLM endpoint appends the API path")
    expect(unchanged == "https://example.com/v1/chat/completions", "full LLM endpoint is not duplicated")
}

do {
    var settings = AppSettings()
    settings.maxRecordingSeconds = 10_000
    expect(settings.maximumRecordingDuration == 300, "recording duration is capped at five minutes")
}

expect(UpdateChecker.isNewer("v0.2.3", than: "0.2.2"), "a newer release tag is offered")
expect(!UpdateChecker.isNewer("v0.2.2", than: "0.2.2"), "the same version is up to date")
expect(UpdateChecker.isNewer("v0.10.0", than: "0.9.1"), "versions compare by number, not text")
expect(!UpdateChecker.isNewer("v0.2.1", than: "0.2.2"), "an older release is not offered")
expect(HotkeyDefinition.soloModifierName(for: 61) == "right_option", "Right Option is recognized as a lone modifier key")
expect((try? HotkeyDefinition(settings: HotkeySettings(key: "right_option", modifiers: [])))?.soloFlag == .maskAlternate, "Right Option alone is a valid dictation key")
expect((try? HotkeyDefinition(settings: HotkeySettings(key: "fn", modifiers: [])))?.isFunctionKey == true, "fn is still the function key")
expect(HotkeyDefinition.displayName(HotkeySettings(key: "right_command", modifiers: []), capsLock: false) == "Right ⌘", "a lone modifier key reads as Right ⌘")
expect(HotkeyDefinition.keyName(for: 49) == "space", "a recorded key code maps back to its settings name")
expect(HotkeyDefinition.displayName(HotkeySettings(key: "space", modifiers: ["command", "option"]), capsLock: false) == "⌥⌘ Space", "a custom shortcut reads in macOS modifier order")
expect(HotkeyDefinition.displayName(HotkeySettings(key: "f13", modifiers: []), capsLock: true) == "Caps Lock", "Caps Lock mapped to F13 reads as Caps Lock")
expect((try? HotkeyDefinition(settings: HotkeySettings(key: "d", modifiers: ["control", "shift"]))) != nil, "a recorded letter with modifiers is a valid hotkey")

do {
    let hotkey = try HotkeyDefinition(settings: HotkeySettings(key: "f13", modifiers: []))
    expect(hotkey.keyCode == 105, "F13 is accepted without modifiers for programmable keys")
} catch {
    failureCount += 1
    fputs("FAIL  F13 hotkey configuration threw: \(error.localizedDescription)\n", stderr)
}

do {
    _ = try HotkeyDefinition(settings: HotkeySettings(key: "space", modifiers: []))
    failureCount += 1
    fputs("FAIL  ordinary unmodified keys remain rejected\n", stderr)
} catch HotkeyError.modifierRequired {
    print("PASS  ordinary unmodified keys remain rejected")
} catch {
    failureCount += 1
    fputs("FAIL  ordinary unmodified key returned the wrong error: \(error.localizedDescription)\n", stderr)
}

do {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("LocalFlow-AudioSelfTest-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let sourceURL = directory.appendingPathComponent("source.caf")
    let outputURL = directory.appendingPathComponent("output.wav")
    let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    let sourceFile = try AVAudioFile(forWriting: sourceURL, settings: format.settings)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000)!
    buffer.frameLength = 48_000
    if let samples = buffer.floatChannelData?[0] {
        for frame in 0..<Int(buffer.frameLength) {
            samples[frame] = sin(Float(frame) * 2 * .pi * 440 / 48_000) * 0.1
        }
    }
    try sourceFile.write(from: buffer)

    try AudioRecorder.convertToWhisperWAV(sourceURL: sourceURL, outputURL: outputURL)
    let outputFile = try AVAudioFile(forReading: outputURL)
    expect(outputFile.fileFormat.sampleRate == 16_000, "audio conversion produces 16 kHz WAV")
    expect(outputFile.fileFormat.channelCount == 1, "audio conversion produces mono WAV")
    expect(outputFile.fileFormat.commonFormat == .pcmFormatInt16, "audio conversion produces signed 16-bit PCM")
    expect(outputFile.length > 15_000 && outputFile.length < 17_000, "audio conversion preserves duration")
} catch {
    failureCount += 1
    fputs("FAIL  audio conversion threw: \(error.localizedDescription)\n", stderr)
}

do {
    // A Bluetooth headset can stop the engine mid-recording; the restarted engine writes a second
    // segment, possibly at another rate, and both must reach whisper as one recording.
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("localflow-segments-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    var sources: [URL] = []
    for (index, rate) in [48_000.0, 24_000.0].enumerated() {
        let url = directory.appendingPathComponent("capture-\(index).caf")
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate))!
        buffer.frameLength = AVAudioFrameCount(rate)
        try file.write(from: buffer)
        sources.append(url)
    }
    let outputURL = directory.appendingPathComponent("out.wav")
    try AudioRecorder.convertToWhisperWAV(sourceURLs: sources, outputURL: outputURL)
    let output = try AVAudioFile(forReading: outputURL)
    expect(output.length == 32_000, "segments at different rates join into one recording")
} catch {
    failureCount += 1
    fputs("FAIL  segment conversion threw: \(error.localizedDescription)\n", stderr)
}

do {
    var machine = DictationStateMachine(doubleTapWindow: 0.35, tapToToggle: true)
    expect(machine.hotkeyDown(at: 10) == [.beginRecording, .showMode(.held)], "tap mode: press begins recording")
    expect(machine.hotkeyUp(at: 10.1) == [.showMode(.handsFree)], "tap mode: quick release keeps recording")
    expect(machine.phase == .recording(.handsFree), "tap mode: quick tap is hands-free")
    expect(machine.hotkeyDown(at: 14) == [.cancelSecondTapTimeout, .finishAndTranscribe], "tap mode: second tap stops")
    expect(machine.hotkeyUp(at: 14.1).isEmpty, "tap mode: second release does nothing")
}

do {
    var machine = DictationStateMachine(doubleTapWindow: 0.35, tapToToggle: true)
    _ = machine.hotkeyDown(at: 10)
    expect(machine.hotkeyUp(at: 12) == [.finishAndTranscribe], "tap mode: a long hold still works as push-to-talk")
}

do {
    var machine = DictationStateMachine(doubleTapWindow: 0.35, tapToToggle: true)
    _ = machine.hotkeyDown(at: 10)
    _ = machine.hotkeyUp(at: 10.1)
    expect(machine.phase.isCapturingAudio, "tap mode: recording counts as capturing for the Return key")
    expect(machine.forceStop() == [.cancelSecondTapTimeout, .finishAndTranscribe], "Return stops a tap-mode recording")
    expect(!machine.phase.isCapturingAudio, "after Return, Return is no longer swallowed")
    expect(machine.forceStop().isEmpty, "a second Return does nothing")
}

expect(!TranscriptCleaner.needsCleanup("Can you check whether the pipeline ran last night?"), "clean text skips cleanup")
expect(TranscriptCleaner.needsCleanup("So um we should ship it."), "filler word needs cleanup")
expect(TranscriptCleaner.needsCleanup("We should ship the the connector."), "repeated word needs cleanup")
expect(TranscriptCleaner.needsCleanup("We should, we should ship it."), "repeated word across a comma needs cleanup")
expect(TranscriptCleaner.needsCleanup("I was going to... never mind."), "trailing off needs cleanup")
expect(!TranscriptCleaner.needsCleanup("Thank you. You did it."), "different words do not count as a repeat")
expect(TranscriptCleaner.needsCleanup(String(repeating: "word ", count: 20)), "long dictation is always cleaned for formatting")
expect(TranscriptCleaner.messages(for: "x").count == 10, "cleanup sends system prompt, four examples and the transcript")
expect(TranscriptCleaner.messages(for: "x").last?["content"] == "<transcript>x</transcript>", "cleanup wraps the transcript in tags")
expect(TranscriptCleaner.unwrap("<transcript> Hi. </transcript>") == "Hi.", "echoed tags are stripped from the output")

do {
    let old = #"{"enabled":true,"hotkey":{"key":"f13","modifiers":[]},"llm":{"enabled":false,"model":"m","baseURL":"http://x","fallbackToRawTranscript":true,"apiKeyEnvironmentVariable":"K"}}"#
    let settings = try JSONDecoder().decode(AppSettings.self, from: Data(old.utf8))
    expect(settings.hotkey.key == "f13" && settings.llm.model == "m", "older settings keep their values")
    expect(settings.tapToToggle && settings.skipCleanupWhenClean && settings.whisperServerURL.hasSuffix("/inference"), "older settings get new defaults")
} catch {
    failureCount += 1
    fputs("FAIL  older settings file threw: \(error)\n", stderr)
}

do {
    let partial = #"{"llm":{"baseURL":"http://127.0.0.1:11434/v1","model":"qwen2.5:7b"}}"#
    let settings = try JSONDecoder().decode(AppSettings.self, from: Data(partial.utf8))
    expect(settings.llm.model == "qwen2.5:7b" && settings.llm.enabled && settings.llm.apiKeyEnvironmentVariable == "LLM_API_KEY", "a partial llm section keeps the other defaults")
    expect(AppSettings().llm.baseURL == "http://127.0.0.1:8179/v1" && !AppSettings().mapCapsLock, "new installs clean up with the bundled server")
} catch {
    failureCount += 1
    fputs("FAIL  partial llm section threw: \(error)\n", stderr)
}

var testTimebase = mach_timebase_info_data_t()
mach_timebase_info(&testTimebase)
let machNow: UInt64 = 1_000_000_000_000
let machNowNanos = machNow / UInt64(testTimebase.denom) * UInt64(testTimebase.numer)
let nsNow: UInt64 = machNowNanos
let machTicksPerSecond = 1_000_000_000 * UInt64(testTimebase.denom) / UInt64(testTimebase.numer)
if testTimebase.numer != testTimebase.denom {
    let half = HotkeyMonitor.eventSeconds(timestamp: machNow - machTicksPerSecond / 2, machNow: machNow, uptimeNanosNow: nsNow * 40, fallback: 9e9)
    expect(abs(half - (Double(machNowNanos) / 1e9 - 0.5)) < 0.001, "a mach-tick event timestamp converts to seconds since boot")
}
let nsEvent = HotkeyMonitor.eventSeconds(timestamp: 5_000_000_000_000 - 250_000_000, machNow: 10, uptimeNanosNow: 5_000_000_000_000, fallback: 9e9)
expect(abs(nsEvent - 4999.75) < 0.000001, "a nanosecond event timestamp reads as seconds since boot")
expect(HotkeyMonitor.eventSeconds(timestamp: 0, machNow: machNow, uptimeNanosNow: nsNow, fallback: 42) == 42, "a zero timestamp falls back to now")
var tapMachine = DictationStateMachine(doubleTapWindow: 0.35, tapToToggle: true)
_ = tapMachine.hotkeyDown(at: 100.0)
// The key-up is handled 1.2 s late, but its event says it moved 0.1 s after the press: still a tap.
expect(tapMachine.hotkeyUp(at: 100.1) == [.showMode(.handsFree)], "a quick tap timed by its own event stays a tap")
expect(HotkeyMonitor.escapeCancels(type: .keyDown, keyCode: 53, isRepeat: false, busy: true), "Escape cancels a dictation that is recording or transcribing")
expect(!HotkeyMonitor.escapeCancels(type: .keyDown, keyCode: 53, isRepeat: false, busy: false), "Escape passes through when nothing is being dictated")
expect(!HotkeyMonitor.escapeCancels(type: .keyDown, keyCode: 53, isRepeat: true, busy: true), "a held Escape cancels once, not on every repeat")
expect(!HotkeyMonitor.escapeCancels(type: .keyDown, keyCode: 36, isRepeat: false, busy: true), "only Escape cancels")

/// Hands the monitor one press of Option+Space, as its tap would. True when the press goes on to the app in front.
func optionSpacePassesThrough(_ monitor: HotkeyMonitor, isRepeat: Bool = false) -> Bool {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: true)!
    event.flags = .maskAlternate
    event.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
    return monitor.handle(type: .keyDown, event: event) != nil
}
var dictationsStarted = 0
let keyMonitor = HotkeyMonitor(onDown: { _ in dictationsStarted += 1 }, onUp: { _ in })
keyMonitor.definition = try? HotkeyDefinition(settings: HotkeySettings(key: "space", modifiers: ["option"]))
keyMonitor.isPaused = { true }
expect(optionSpacePassesThrough(keyMonitor) && dictationsStarted == 0, "while a new shortcut is recorded, the current key reaches the recorder and starts nothing")
keyMonitor.isPaused = { false }
expect(!optionSpacePassesThrough(keyMonitor, isRepeat: true) && dictationsStarted == 0, "a shortcut still held from recording it starts nothing")
expect(!optionSpacePassesThrough(keyMonitor) && dictationsStarted == 1, "a fresh press of the dictation key starts a dictation and is swallowed")
expect(!optionSpacePassesThrough(keyMonitor, isRepeat: true) && dictationsStarted == 1, "holding the dictation key starts one dictation, not one per repeat")

// Modifiers with no other key, such as ⌃⇧. Key codes: 55 ⌘, 56 ⇧, 58 ⌥, 59 ⌃ (left), 54 ⌘ (right), 63 fn.
let control: CGEventFlags = .maskControl, shift: CGEventFlags = .maskShift, command: CGEventFlags = .maskCommand, option: CGEventFlags = .maskAlternate
let controlShift = HotkeySettings(key: "", modifiers: ["control", "shift"])

/// What the recorder makes of a run of modifier presses: the key it saves, or nil when it saves nothing.
func recordedKey(_ presses: [(CGKeyCode, CGEventFlags)], otherInput: [UInt32] = []) -> HotkeySettings? {
    var gesture = ModifierGesture()
    for (index, press) in presses.enumerated() {
        if gesture.modifierChanged(press.0, flags: press.1, otherInput: index < otherInput.count ? otherInput[index] : otherInput.last ?? 0) {
            return HotkeyDefinition.settings(for: gesture)
        }
    }
    return nil
}
expect(recordedKey([(55, command), (56, [command, shift]), (56, command), (55, [])]) == HotkeySettings(key: "", modifiers: ["shift", "command"]), "⌘ and ⇧ pressed together record on the first try")
expect(recordedKey([(58, option), (56, [option, shift]), (58, shift), (56, [])]) == HotkeySettings(key: "", modifiers: ["option", "shift"]), "it does not matter which modifier is let go first")
expect(recordedKey([(61, option), (61, [])]) == HotkeySettings(key: "right_option"), "one modifier on its own still records as that key")
expect(recordedKey([(63, .maskSecondaryFn), (63, [])]) == HotkeySettings(key: "fn"), "fn on its own records as fn")
expect(recordedKey([(63, .maskSecondaryFn), (59, [.maskSecondaryFn, control]), (59, .maskSecondaryFn), (63, [])]) == nil, "fn with another modifier is not a dictation key")
expect(recordedKey([(55, command), (54, command), (54, command), (55, [])]) == nil, "the left and right key of one modifier are not a dictation key")
expect(recordedKey([(55, command), (56, [command, shift]), (56, command), (55, [])], otherInput: [7, 7, 8, 8]) == nil, "⇧⌘4 taken by macOS does not record as ⇧⌘")
expect(recordedKey([(55, command), (59, control), (56, [control, shift]), (56, control), (59, [])], otherInput: [7, 9, 9, 9, 9]) == controlShift, "a modifier let go in another app does not spoil the next press")

expect(HotkeyDefinition.displayName(controlShift, capsLock: false) == "⌃⇧", "modifiers with no key read as ⌃⇧")
expect(HotkeyDefinition.displayName(HotkeySettings(key: "", modifiers: ["Shift", "cmd"]), capsLock: false) == "⇧⌘", "modifier names from a hand-written settings file read the same")
do {
    _ = try HotkeyDefinition(settings: HotkeySettings(key: "", modifiers: ["shift"]))
    expect(false, "one modifier with no key is refused")
} catch HotkeyError.twoModifiersRequired {
    expect(true, "one modifier with no key is refused")
} catch {
    expect(false, "one modifier with no key is refused, but as: \(error.localizedDescription)")
}

/// A monitor whose dictation key is ⌃⇧, with a stand-in for the Mac-wide count of keys and clicks.
final class ModifierRig {
    var log = "", passedThrough = true, clicks: UInt32 = 0, capturing = false, transcribing = false
    private(set) lazy var monitor: HotkeyMonitor = {
        let monitor = HotkeyMonitor(onDown: { [unowned self] _ in log += "down " }, onUp: { [unowned self] _ in log += "up " })
        monitor.definition = try? HotkeyDefinition(settings: controlShift)
        monitor.onCancel = { [unowned self] in log += "cancel " }
        monitor.isCapturing = { [unowned self] in capturing }
        monitor.isBusy = { [unowned self] in capturing || transcribing }
        monitor.otherInput = { [unowned self] in clicks }
        return monitor
    }()
    func send(_ type: CGEventType, _ code: CGKeyCode, _ flags: CGEventFlags) {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: type != .keyUp)!
        event.type = type
        event.flags = flags
        if monitor.handle(type: type, event: event) == nil { passedThrough = false }
    }
    /// A volume or brightness key (subtype 8), or another system event.
    func sendSystem(subtype: Int16) {
        let event = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                       context: nil, subtype: subtype, data1: 0, data2: 0)!.cgEvent!
        if monitor.handle(type: event.type, event: event) == nil { passedThrough = false }
    }
    func press() { send(.flagsChanged, 59, control); send(.flagsChanged, 56, [control, shift]) }
    func letGo() { send(.flagsChanged, 56, control); send(.flagsChanged, 59, []) }
    func wait(_ seconds: TimeInterval) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }
}
let held = HotkeyMonitor.holdDelay + 0.1

var rig = ModifierRig()
rig.press()
expect(rig.log.isEmpty, "⌃⇧ going down starts nothing yet: it may be the start of ⌃⇧ Tab")
rig.letGo()
expect(rig.log == "down up " && rig.passedThrough, "⌃⇧ let go is one tap, and the app in front still sees the keys")
rig.press(); rig.letGo()
expect(rig.log == "down up down up ", "a second ⌃⇧ is a second tap")

rig = ModifierRig()
rig.press(); rig.send(.keyDown, 48, [control, shift]); rig.send(.keyUp, 48, [control, shift]); rig.letGo()
expect(rig.log.isEmpty && rig.passedThrough, "⌃⇧ Tab is not a tap of ⌃⇧, and reaches the app")
rig.press(); rig.clicks += 1; rig.letGo()
expect(rig.log.isEmpty, "a ⌃⇧ click is not a tap of ⌃⇧")
rig.press(); rig.send(.flagsChanged, 58, [control, shift, option]); rig.send(.flagsChanged, 58, [control, shift]); rig.letGo()
expect(rig.log.isEmpty, "⌃⌥⇧ is not a tap of ⌃⇧")
rig.press(); rig.letGo()
expect(rig.log == "down up ", "a clean ⌃⇧ right after those still counts")

rig = ModifierRig()
rig.press(); rig.wait(held)
expect(rig.log == "down ", "holding ⌃⇧ starts push-to-talk")
rig.letGo()
expect(rig.log == "down up ", "letting go ends push-to-talk once, with no extra tap")

rig = ModifierRig()
rig.press(); rig.wait(held); rig.send(.keyDown, 48, [control, shift]); rig.letGo()
expect(rig.log == "down cancel ", "a slow ⌃⇧ Tab drops the recording it started")
rig = ModifierRig()
rig.press(); rig.wait(held); rig.send(.flagsChanged, 58, [control, shift, option]); rig.send(.flagsChanged, 58, [control, shift]); rig.letGo()
expect(rig.log == "down cancel ", "a slow ⌃⌥⇧ drops the recording it started")
rig = ModifierRig()
rig.press(); rig.wait(held + HotkeyMonitor.shortcutWindow); rig.send(.keyDown, 48, [control, shift]); rig.clicks += 1; rig.letGo()
expect(rig.log == "down up ", "a key hit by accident later in push-to-talk does not lose the dictation")

rig = ModifierRig()
rig.capturing = true
rig.press(); rig.wait(held)
expect(rig.log.isEmpty, "while dictating, holding ⌃⇧ does not end the dictation, so a slow ⌃⇧ Tab cannot")
rig.letGo()
expect(rig.log == "down up ", "while dictating, letting go of ⌃⇧ ends it")

rig = ModifierRig()
rig.transcribing = true
rig.press(); rig.wait(held); rig.send(.keyDown, 21, [control, shift]); rig.letGo()
expect(rig.log.isEmpty, "a slow ⌃⇧4 while the last dictation is transcribed does not cancel it")
rig = ModifierRig()
rig.press(); rig.sendSystem(subtype: 8); rig.letGo()
expect(rig.log.isEmpty && rig.passedThrough, "⌃⇧ with a volume key is not a tap of ⌃⇧, and the volume still changes")
rig.press(); rig.sendSystem(subtype: 7); rig.letGo()
expect(rig.log == "down up ", "other system events do not spoil a tap")

rig = ModifierRig()
rig.press(); rig.monitor.isPaused = { true }; rig.send(.flagsChanged, 56, control); rig.monitor.isPaused = { false }; rig.wait(held); rig.send(.flagsChanged, 59, [])
expect(rig.log.isEmpty, "a press handed over to the recorder starts nothing")

do {
    let silent = try WhisperTranscriber.serverTranscript(statusCode: 200, body: Data())
    let blank = try WhisperTranscriber.serverTranscript(statusCode: 200, body: Data(" [BLANK_AUDIO]\n".utf8))
    let quiet = try WhisperTranscriber.serverTranscript(statusCode: 200, body: Data("(silence)".utf8))
    let words = try WhisperTranscriber.serverTranscript(statusCode: 200, body: Data(" Hello there.\n".utf8))
    expect(silent == "" && blank == "" && quiet == "", "a server that heard no speech returns nothing, not an error")
    expect(words == "Hello there.", "a server transcript is trimmed and kept")
    expect((try? WhisperTranscriber.serverTranscript(statusCode: 500, body: Data("boom".utf8))) == nil, "a server error still falls back to whisper-cli")
} catch {
    failureCount += 1
    fputs("FAIL  serverTranscript threw: \(error)\n", stderr)
}

expect(WhisperTranscriber.isTooShortForSpeech(frames: 0) && !WhisperTranscriber.isTooShortForSpeech(frames: 16_000), "a recording with no audio frames is no speech, a second of audio is transcribed")
do {
    let empty = FileManager.default.temporaryDirectory.appendingPathComponent("localflow-selftest-empty.wav")
    try WhisperTranscriber.silentWAV(seconds: 0).write(to: empty)
    expect(WhisperTranscriber.audioFrames(empty) == 0, "an empty recording reads as zero frames")
} catch {
    failureCount += 1
    fputs("FAIL  empty recording threw: \(error)\n", stderr)
}

do {
    var settings = AppSettings()
    settings.builtInStyles = true
    expect(Personalization.style(forApp: "com.tinyspeck.slackmacgap", settings: settings) == .casual, "Slack writes casually with built-in styles on")
    expect(Personalization.style(forApp: "com.apple.mail", settings: settings) == .formal, "Mail writes formally with built-in styles on")
    expect(Personalization.style(forApp: "com.apple.Terminal", settings: settings) == .standard, "an unlisted app gets the default style")
    expect(Personalization.style(forApp: nil, settings: settings) == .standard, "no front app gets the default style")
    settings.appStyles = ["com.tinyspeck.slackmacgap": "Formal", "com.apple.Terminal": "raw", "x.y": "nonsense"]
    settings.defaultStyle = .casual
    expect(Personalization.style(forApp: "com.tinyspeck.slackmacgap", settings: settings) == .formal, "appStyles overrides the built-in list, in any case")
    expect(Personalization.style(forApp: "com.apple.Terminal", settings: settings) == .raw, "an app can be set to raw")
    expect(Personalization.style(forApp: "x.y", settings: settings) == .casual, "an unknown style name falls back to the default")
}

do {
    var dictionary = DictionarySettings()
    expect(Personalization.whisperPrompt(dictionary) == nil, "no words sends no Whisper prompt")
    dictionary.words = ["Loofy", " Porkbun ", "", "loofy"]
    dictionary.replacements = ["ingest data": "Ingest Data", "kay eight s": "k8s"]
    expect(Personalization.spellings(dictionary) == ["Loofy", "Porkbun", "Ingest Data", "k8s"], "spellings are trimmed, de-duplicated, then replacement targets")
    expect(Personalization.whisperPrompt(dictionary) == "Loofy, Porkbun, Ingest Data, k8s", "words become a comma-separated Whisper prompt")
    dictionary.words = (0..<300).map { "Word\($0)" }
    expect((Personalization.whisperPrompt(dictionary)?.count ?? 0) <= Personalization.whisperPromptCharacterLimit, "a long dictionary is trimmed to fit Whisper's prompt")
}

do {
    let replacements = ["ingest": "IngestHQ", "ingest data": "Ingest Data", "c++": "C++", "a$1": "$5"]
    expect(Personalization.applyReplacements("ask ingest  DATA about ingestion", replacements) == "ask Ingest Data about ingestion", "replacements match whole phrases in any case, longest first")
    expect(Personalization.applyReplacements("I like c++.", replacements) == "I like C++.", "replacement keys with symbols are matched literally")
    expect(Personalization.applyReplacements("price a$1 now", replacements) == "price $5 now", "replacement text is inserted literally")
}

do {
    let snippets = ["my calendar link": "https://cal.com/ryan", "sign off": "Best,\nRyan"]
    expect(Personalization.wholeSnippet("My calendar link.", snippets) == "https://cal.com/ryan", "a dictation that is only a trigger pastes the snippet")
    expect(Personalization.wholeSnippet("Here is my calendar link.", snippets) == nil, "a longer dictation is not a whole snippet")
    expect(Personalization.expandSnippets("Book a time here: my calendar link.", snippets) == "Book a time here: https://cal.com/ryan.", "a trigger inside text is replaced in place")
    expect(Personalization.expandSnippets("My Calendar Link works", snippets) == "https://cal.com/ryan works", "inline triggers match in any case")
    expect(Personalization.expandSnippets("a calendar linked", snippets) == "a calendar linked", "partial words do not trigger a snippet")
}

do {
    expect(Personalization.finish("Sounds good.", style: .casual) == "Sounds good", "casual drops the closing period")
    expect(Personalization.finish("Wait for it...", style: .casual) == "Wait for it...", "casual keeps an ellipsis")
    expect(Personalization.finish("1. One.\n2. Two.", style: .casual) == "1. One.\n2. Two.", "casual leaves multi-line text alone")
    expect(Personalization.finish("Sounds good.", style: .formal) == "Sounds good.", "formal keeps the period")
}

do {
    let casual = TranscriptCleaner.messages(for: "x", style: .casual, spellings: ["Loofy"])
    expect(casual.count == 12, "a style adds one worked example")
    expect(TranscriptCleaner.messages(for: "x", style: .formal).count == 14, "formal adds two worked examples, one without a sign-off")
    expect(casual.first?["content"]?.contains("Style: a chat message") == true, "casual adds its rule to the system prompt")
    expect(casual.first?["content"]?.hasSuffix("Spell these words exactly as written here: Loofy.") == true, "dictionary words become a spelling rule")
    expect(TranscriptCleaner.messages(for: "x", style: .standard).first?["content"] == TranscriptCleaner.systemPrompt, "standard keeps the original prompt")
}

do {
    let json = #"{"dictionary":{"words":["Loofy"]},"defaultStyle":"casual","appStyles":{"a.b":"formal"}}"#
    let settings = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
    expect(settings.dictionary.words == ["Loofy"] && settings.dictionary.snippets.isEmpty, "a partial dictionary keeps the other defaults")
    expect(settings.defaultStyle == .casual && settings.appStyles["a.b"] == "formal", "styles load from settings")
} catch {
    failureCount += 1
    fputs("FAIL  dictionary settings threw: \(error)\n", stderr)
}

expect(DictionarySettings.words(fromRows: [" Snowflake ", "", "snowflake", "Qwen"]) == ["Snowflake", "Qwen"], "the word list is trimmed, has no blanks and no duplicates")
expect(DictionarySettings.pairs(fromRows: [("Postgress", "Postgres"), ("postgress", "Other"), ("Jest", ""), ("", "x"), (" Alima ", " Ollama ")]) == ["Postgress": "Postgres", "Alima": "Ollama"], "a half-filled row is dropped and the first of two same keys wins")
expect(DictionarySettings.rows(["b": "2", "A": "1"]).map { $0.0 } == ["A", "b"], "rows show in the same order each time")
expect(Personalization.correctionCandidate(" Postgress, ") == "Postgress" && Personalization.correctionCandidate(" . ") == nil, "a selected word loses its punctuation")

do {
    var voice = AppSettings()
    expect(Personalization.style(forApp: "com.tinyspeck.slackmacgap", host: nil, settings: voice) == .standard
           && Personalization.style(forApp: "company.thebrowser.Browser", host: "www.linkedin.com", settings: voice) == .standard,
           "built-in styles are off by default")
    voice.siteStyles = ["example.com": "formal"]
    expect(Personalization.style(forApp: "com.google.Chrome", host: "example.com", settings: voice) == .formal, "your own site rule applies with built-ins off")
    voice.siteStyles = [:]
    voice.builtInStyles = true
    expect(Personalization.style(forApp: "company.thebrowser.Browser", host: "www.linkedin.com", settings: voice) == .post, "LinkedIn in a browser writes a post")
    expect(Personalization.style(forApp: "com.tinyspeck.slackmacgap", host: nil, settings: voice) == .casual, "with no tab the app decides")
    expect(Personalization.style(forApp: "com.google.Chrome", host: "notlinkedin.com", settings: voice) == voice.defaultStyle, "a lookalike domain is not LinkedIn")
    voice.siteStyles = ["linkedin.com": "casual"]
    expect(Personalization.style(forApp: "com.google.Chrome", host: "linkedin.com", settings: voice) == .casual, "your site rule beats the built-in one")
    voice.styleExamples = ["casual": ["Ok sweet - maybe at the gym? Shouldn\u{2019}t take long"], "post": ["Line one.\n\nSee https://example.com\nLast line."]]
    let casual = Personalization.personalExamples(voice, style: .casual)
    expect(casual.count == 1 && casual[0].written.hasPrefix("Ok sweet") && casual[0].spoken.hasPrefix("ok um sweet") && !casual[0].spoken.contains("?"), "your message becomes a spoken to written example")
    expect(Personalization.personalExamples(voice, style: .post)[0].written == "Line one.\n\nLast line.", "a line with a link is left out of an example")
    let turns = TranscriptCleaner.messages(for: "hi", style: .casual, personal: casual)
    expect(turns.contains { $0["content"] == casual[0].written } && !turns.contains { ($0["content"] ?? "").contains("3 PM tomorrow") }, "your examples replace the generic one")
    expect(TranscriptCleaner.messages(for: "hi", style: .standard, personal: casual).count == TranscriptCleaner.messages(for: "hi").count, "standard style ignores personal examples")
}

expect(Personalization.finish("Over the last 8 months we built it. Any API to any destination.", style: .post) == "Over the last 8 months we built it.\n\nAny API to any destination.", "a post gets a paragraph per sentence")
expect(Personalization.finish("It went from 4.5 to 6. Done.", style: .post) == "It went from 4.5 to 6.\n\nDone.", "a decimal does not end a sentence")
expect(Personalization.finish("Line one.\n\nLine two.", style: .post) == "Line one.\n\nLine two.", "a post that already has paragraphs is left alone")


if failureCount > 0 {
    fputs("\n\(failureCount) self-test(s) failed.\n", stderr)
    exit(1)
}
print("\nAll LocalFlow self-tests passed.")
