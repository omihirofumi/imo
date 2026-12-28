import AppKit
import ApplicationServices
import Carbon
import Foundation
import ImoCore
import InputMethodKit

private let appBundleID = "io.github.omihirofumi.inputmethod.Imo"
private let inputModeID = "io.github.omihirofumi.inputmethod.Imo.Ascii"
private let lsregisterPath = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
private let expectedModelSHA256 = "4de930c06bef8c263aa1aa40684af206db4ce1b96375b3b8ed0ea508e0b14f6c"

enum CLIError: Error, CustomStringConvertible {
    case message(String)
    var description: String {
        switch self {
        case .message(let text): return text
        }
    }
}

func runGenerateIcon(outputPath: String) throws {
    let sizes: [(points: CGFloat, pixels: Int)] = [(18, 18), (18, 36)]
    let representations: [NSBitmapImageRep] = sizes.compactMap { entry in
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: entry.pixels,
            pixelsHigh: entry.pixels,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }
        rep.size = NSSize(width: entry.points, height: entry.points)

        guard let context = NSGraphicsContext(bitmapImageRep: rep) else {
            return nil
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context

        let cg = context.cgContext
        cg.clear(CGRect(x: 0, y: 0, width: entry.points, height: entry.points))

        let boxRect = NSRect(x: 1.5, y: 2.5, width: 15, height: 13)
        let boxPath = NSBezierPath(roundedRect: boxRect, xRadius: 3.0, yRadius: 3.0)
        boxPath.lineWidth = 1.25
        NSColor.black.setStroke()
        boxPath.stroke()

        let text = "im" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 8.5, weight: .semibold),
            .foregroundColor: NSColor.black,
        ]
        let textSize = text.size(withAttributes: attributes)
        let textOrigin = NSPoint(
            x: boxRect.midX - textSize.width / 2.0,
            y: boxRect.midY - textSize.height / 2.0 + 0.2
        )
        text.draw(at: textOrigin, withAttributes: attributes)

        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    guard let tiffData = NSBitmapImageRep.tiffRepresentationOfImageReps(in: representations) else {
        throw CLIError.message("Failed to encode TIFF representation")
    }
    let outputURL = URL(fileURLWithPath: outputPath)
    try FileManager.default.createDirectory(
        at: outputURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try tiffData.write(to: outputURL)
    print("Generated template icon at \(outputPath)")
}

private func cleanupDuplicateLaunchServicesRegistrations(keeping canonicalURL: URL) {
    let canonicalPath = canonicalURL.standardizedFileURL.path
    let registered = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: appBundleID)
    for url in registered {
        let candidatePath = url.standardizedFileURL.path
        if candidatePath != canonicalPath {
            _ = shellOutput(lsregisterPath, ["-u", candidatePath])
        }
    }
    _ = shellOutput(lsregisterPath, ["-f", canonicalPath])
}

private func ensureHIToolboxEnabledInputSources() -> Bool {
    let domain = "com.apple.HIToolbox" as CFString
    let key = "AppleEnabledInputSources" as CFString
    var entries = (CFPreferencesCopyAppValue(key, domain) as? [[String: Any]]) ?? []

    let hasMode = entries.contains {
        ($0["Bundle ID"] as? String) == appBundleID
            && ($0["Input Mode"] as? String) == inputModeID
            && ($0["InputSourceKind"] as? String) == "Input Mode"
    }
    let hasMethod = entries.contains {
        ($0["Bundle ID"] as? String) == appBundleID
            && ($0["InputSourceKind"] as? String) == "Keyboard Input Method"
    }

    var changed = false
    if !hasMode {
        entries.append([
            "Bundle ID": appBundleID,
            "Input Mode": inputModeID,
            "InputSourceKind": "Input Mode",
        ])
        changed = true
    }
    if !hasMethod {
        entries.append([
            "Bundle ID": appBundleID,
            "InputSourceKind": "Keyboard Input Method",
        ])
        changed = true
    }

    guard changed else { return false }

    CFPreferencesSetAppValue(key, entries as CFArray, domain)
    CFPreferencesAppSynchronize(domain)
    DistributedNotificationCenter.default().postNotificationName(
        NSNotification.Name(rawValue: kTISNotifyEnabledKeyboardInputSourcesChanged as String),
        object: nil,
        userInfo: nil,
        deliverImmediately: true
    )
    return true
}

func runRegister(appPath: String, selectAfterEnable: Bool) throws {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
    }
    let appURL = URL(fileURLWithPath: (appPath as NSString).expandingTildeInPath).standardizedFileURL
    guard FileManager.default.fileExists(atPath: appURL.path) else {
        throw CLIError.message("App bundle not found: \(appURL.path)")
    }

    cleanupDuplicateLaunchServicesRegistrations(keeping: appURL)

    let registerStatus = TISRegisterInputSource(appURL as CFURL)
    if registerStatus != noErr {
        throw CLIError.message("TISRegisterInputSource failed with OSStatus \(registerStatus)")
    }
    print("TISRegisterInputSource OK: \(appURL.path)")

    let prefsUpdated = ensureHIToolboxEnabledInputSources()
    if prefsUpdated {
        print("Updated com.apple.HIToolbox AppleEnabledInputSources for \(appBundleID)")
    }

    let candidates = [appBundleID, inputModeID]
    var registeredSources: [TISInputSource] = []
    for attempt in 0..<5 {
        registeredSources.removeAll(keepingCapacity: true)
        var allFound = true
        for id in candidates {
            let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
            guard let list = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource],
                  !list.isEmpty
            else {
                allFound = false
                continue
            }
            registeredSources.append(contentsOf: list)
        }
        if allFound { break }
        if attempt < 4 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
    }

    for source in registeredSources {
        let id: String
        if let rawID = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) {
            id = Unmanaged<CFString>.fromOpaque(rawID).takeUnretainedValue() as String
        } else {
            id = inputModeID
        }
        let enableStatus = TISEnableInputSource(source)
        if enableStatus == noErr {
            print("TISEnableInputSource OK: \(id)")
        } else {
            print("TISEnableInputSource returned OSStatus \(enableStatus) for \(id)")
        }
    }

    guard !registeredSources.isEmpty else {
        throw CLIError.message("Registered bundle but could not find input source \(inputModeID)")
    }

    if prefsUpdated {
        // SIGKILL prevents TextInputMenuAgent from flushing stale in-memory prefs back to cfprefsd.
        _ = shellOutput("/usr/bin/killall", ["-9", "TextInputMenuAgent"])
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
    }

    if selectAfterEnable {
        let filter = [kTISPropertyInputSourceID as String: inputModeID] as CFDictionary
        if let list = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource],
           let mode = list.first
        {
            let selectStatus = TISSelectInputSource(mode)
            if selectStatus == noErr {
                print("TISSelectInputSource OK: \(inputModeID)")
                DistributedNotificationCenter.default().postNotificationName(
                    NSNotification.Name(rawValue: kTISNotifySelectedKeyboardInputSourceChanged as String),
                    object: nil,
                    userInfo: nil,
                    deliverImmediately: true
                )
            } else {
                print("TISSelectInputSource returned OSStatus \(selectStatus) for \(inputModeID)")
            }
        }
    }
    RunLoop.current.run(until: Date().addingTimeInterval(0.5))
}

func shellOutput(_ executable: String, _ arguments: [String]) -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do {
        try process.run()
        process.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (process.terminationStatus, output)
    } catch {
        return (1, error.localizedDescription)
    }
}

func runDoctor() -> Int32 {
    var hasFailure = false
    let installedAppURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Input Methods/Imo.app", isDirectory: true)

    print("=== Imo Doctor ===")

    if FileManager.default.fileExists(atPath: installedAppURL.path) {
        print("[OK] Installed bundle: \(installedAppURL.path)")
        let codesign = shellOutput("/usr/bin/codesign", ["--verify", "--deep", "--strict", installedAppURL.path])
        if codesign.status == 0 {
            print("[OK] Code signature valid")
        } else {
            print("[FAIL] Code signature invalid: \(codesign.output)")
            hasFailure = true
        }
    } else {
        print("[FAIL] Installed bundle missing: \(installedAppURL.path)")
        hasFailure = true
    }

    let canonicalPath = installedAppURL.standardizedFileURL.path
    let registeredPaths = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: appBundleID)
        .map { $0.standardizedFileURL.path }
    if registeredPaths == [canonicalPath] {
        print("[OK] LaunchServices registration unique: \(canonicalPath)")
    } else {
        print("[FAIL] LaunchServices registration unexpected (expected [\(canonicalPath)], got \(registeredPaths))")
        hasFailure = true
    }

    let filter = [kTISPropertyInputSourceID as String: inputModeID] as CFDictionary
    let activeList = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] ?? []
    let hitoolbox = shellOutput("/usr/bin/defaults", ["read", "com.apple.HIToolbox", "AppleEnabledInputSources"])
    let inHIToolboxPrefs = hitoolbox.status == 0 && hitoolbox.output.contains(appBundleID)

    if let list = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource],
       let source = list.first
    {
        var enabled = false
        if let rawPtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsEnabled) {
            let cfBool = Unmanaged<CFBoolean>.fromOpaque(rawPtr).takeUnretainedValue()
            enabled = CFBooleanGetValue(cfBool)
        }
        if enabled && !activeList.isEmpty && inHIToolboxPrefs {
            print("[OK] TIS input source registered & enabled in menu bar (inHIToolboxPrefs=true): \(inputModeID)")
        } else {
            print("[FAIL] TIS input source incomplete (enabled=\(enabled), activeList=\(!activeList.isEmpty), inHIToolboxPrefs=\(inHIToolboxPrefs)): \(inputModeID)")
            hasFailure = true
        }
    } else {
        print("[FAIL] TIS input source not found: \(inputModeID)")
        hasFailure = true
    }

    if let modelURL = KanaKanjiConversionProvider.defaultZenzaiModelURL() {
        let size = (try? FileManager.default.attributesOfItem(atPath: modelURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        let shaResult = shellOutput("/usr/bin/shasum", ["-a", "256", modelURL.path])
        let actualSHA = shaResult.output.split(separator: " ").first.map(String.init) ?? ""
        if actualSHA == expectedModelSHA256 {
            print("[OK] Zenzai model valid: \(modelURL.path) (\(size) bytes, sha256 matches)")
        } else {
            print("[WARN] Zenzai model present with different sha256: \(modelURL.path) (\(size) bytes, sha256=\(actualSHA))")
        }
    } else {
        print("[WARN] Zenzai model not found; dictionary-only fallback active")
    }

    if AXIsProcessTrusted() {
        print("[OK] Accessibility (current process): trusted")
    } else {
        print("[WARN] Accessibility (current process): not trusted (note: macOS tracks TCC per-app; toggle Imo.app ON in System Settings > Privacy & Security > Accessibility for terminal CGEvent Backspace)")
    }

    return hasFailure ? 1 : 0
}

@MainActor
final class SimulatedRexClient: NSView, @MainActor NSTextInputClient {
    enum Mode {
        case rexHandleEvent
        case ghosttyInterpretKeyEvents

        var label: String {
            switch self {
            case .rexHandleEvent: return "Rex"
            case .ghosttyInterpretKeyEvents: return "Ghostty"
            }
        }

        var bundleIdentifier: String {
            switch self {
            case .rexHandleEvent: return "com.superlogical.rex"
            case .ghosttyInterpretKeyEvents: return "com.mitchellh.ghostty"
            }
        }
    }

    let mode: Mode
    var ptyEvents: [String] = []
    var remoteLine: String = ""
    var marked: String = ""
    var keyTextAccumulator: [String]?
    private var markedBefore = false
    private var didReceiveIMECallback = false

    init(mode: Mode, frame frameRect: NSRect) {
        self.mode = mode
        super.init(frame: frameRect)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func beginEvent() {
        markedBefore = !marked.isEmpty
        didReceiveIMECallback = false
        keyTextAccumulator = []
    }

    func finishEvent(handled: Bool, isControlOnly: Bool = false, fallbackText: String? = nil, isDelete: Bool = false) {
        defer { keyTextAccumulator = nil }
        switch mode {
        case .rexHandleEvent:
            if handled && !didReceiveIMECallback && !markedBefore && marked.isEmpty && isControlOnly {
                ptyEvents.append("KEY:\n")
                remoteLine.append("\n")
            } else if !handled && !didReceiveIMECallback {
                if isDelete {
                    receiveUnhandledDelete()
                } else if let fallbackText {
                    receiveUnhandledChar(fallbackText)
                }
            }
        case .ghosttyInterpretKeyEvents:
            let composing = !marked.isEmpty || markedBefore
            let hasAccumulated = !(keyTextAccumulator?.isEmpty ?? true)
            if !composing && !hasAccumulated {
                if isDelete {
                    receiveUnhandledDelete()
                } else if let fallbackText {
                    receiveUnhandledChar(fallbackText)
                }
            }
        }
    }

    func receiveUnhandledDelete() {
        ptyEvents.append("BS")
        if !remoteLine.isEmpty {
            remoteLine.removeLast()
        }
    }

    func receiveUnhandledChar(_ text: String) {
        ptyEvents.append("KEY:\(text)")
        remoteLine.append(text)
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        let str = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        didReceiveIMECallback = true
        marked = ""
        keyTextAccumulator?.append(str)
        ptyEvents.append("INSERT:\(str)")
        remoteLine.append(str)
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        didReceiveIMECallback = true
        marked = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
    }

    func unmarkText() {
        didReceiveIMECallback = true
        marked = ""
    }

    func selectedRange() -> NSRange {
        NSRange(location: NSNotFound, length: 0)
    }

    func markedRange() -> NSRange {
        marked.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: marked.utf16.count)
    }

    func hasMarkedText() -> Bool {
        !marked.isEmpty
    }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        nil
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        [.underlineStyle]
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        .zero
    }

    func characterIndex(for point: NSPoint) -> Int {
        NSNotFound
    }
}

@MainActor
private func verifyTerminalE2E(mode: SimulatedRexClient.Mode, provider: KanaKanjiConversionProvider) throws {
    let client = SimulatedRexClient(mode: mode, frame: NSRect(x: 0, y: 0, width: 400, height: 100))
    let engine = InputSessionEngine(
        conversionProvider: provider,
        queryClient: { _ in
            ClientQueryContext(
                bundleIdentifier: mode.bundleIdentifier,
                selectedRangeLocation: nil,
                selectedRangeLength: 0,
                precedingText: nil,
                leftContext: ""
            )
        },
        isAccessibilityTrusted: { true }
    )

    var postedDeleteCount = 0
    func apply(_ effects: [EngineEffect]) {
        for effect in effects {
            switch effect {
            case .postTerminalDeletes(let count, _):
                postedDeleteCount = count
            case .setMarkedText(let text, _):
                client.setMarkedText(
                    text,
                    selectedRange: NSRange(location: text.utf16.count, length: 0),
                    replacementRange: NSRange(location: NSNotFound, length: 0)
                )
            case .insertText(let text):
                client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            case .replayQueuedEvent(let queued):
                apply(engine.handle(queued).effects)
            default:
                break
            }
        }
    }

    func dispatch(
        _ event: ImoEvent,
        isControlOnly: Bool = false,
        fallbackText: String? = nil,
        isDelete: Bool = false
    ) -> EngineOutput {
        client.beginEvent()
        let out = engine.handle(event)
        apply(out.effects)
        client.finishEvent(handled: out.handled, isControlOnly: isControlOnly, fallbackText: fallbackText, isDelete: isDelete)
        return out
    }

    for ch in "git push shiteoite" {
        let ev: ImoEvent = ch == " " ? .space(shift: false) : .character(ch, modifiers: [])
        _ = dispatch(ev, fallbackText: String(ch))
    }

    _ = dispatch(.controlJ, isControlOnly: true, fallbackText: "\n")
    guard postedDeleteCount == 10 else {
        throw CLIError.message("\(mode.label) expected 10 posted deletes (9 + placeholder), got \(postedDeleteCount)")
    }
    guard client.marked == InputSessionEngine.terminalPlaceholderMarkedText else {
        throw CLIError.message("\(mode.label) expected placeholder marked text after Ctrl+J, got '\(client.marked)'")
    }
    guard !client.ptyEvents.contains("KEY:\n") else {
        throw CLIError.message("\(mode.label) leaked Ctrl+J newline to PTY: events=\(client.ptyEvents)")
    }

    let bsCountBefore = client.ptyEvents.filter { $0 == "BS" }.count
    for i in 0..<postedDeleteCount {
        _ = dispatch(.backspace, isDelete: true)
        if i == 0 {
            let bsCountAfterFirst = client.ptyEvents.filter { $0 == "BS" }.count
            guard bsCountAfterFirst == bsCountBefore, client.marked.isEmpty else {
                throw CLIError.message("\(mode.label) delete #1 must clear placeholder without sending BS: marked='\(client.marked)' events=\(client.ptyEvents)")
            }
        }
    }

    let emittedBSCount = client.ptyEvents.filter { $0 == "BS" }.count - bsCountBefore
    guard emittedBSCount == 9 else {
        throw CLIError.message("\(mode.label) expected exactly 9 BS events after placeholder clear, got \(emittedBSCount)")
    }
    guard client.remoteLine == "git push ", client.marked.isEmpty else {
        throw CLIError.message("\(mode.label) unexpected line/marked after deletes: line='\(client.remoteLine)' marked='\(client.marked)'")
    }

    let queuedFastKey = engine.handle(.character("x", modifiers: []))
    guard queuedFastKey.handled else {
        throw CLIError.message("\(mode.label) fast key during deletion must be queued")
    }

    client.beginEvent()
    let sentinelOut = engine.handle(.syntheticSentinel(keyUp: false))
    apply(sentinelOut.effects)
    client.finishEvent(handled: sentinelOut.handled)
    _ = engine.handle(.syntheticSentinel(keyUp: true))

    guard client.remoteLine == "git push しておいてx" else {
        throw CLIError.message("\(mode.label) FIFO delete+sentinel+replay failed: expected 'git push しておいてx', got '\(client.remoteLine)'")
    }
    guard engine.buffer.text == "x" else {
        throw CLIError.message("\(mode.label) buffer after queued key replay failed: expected 'x', got '\(engine.buffer.text)'")
    }

    let firstBS = client.ptyEvents.firstIndex(of: "BS") ?? -1
    let firstInsert = client.ptyEvents.firstIndex(of: "INSERT:しておいて") ?? -1
    guard firstBS >= 0 && firstInsert > firstBS else {
        throw CLIError.message("\(mode.label) PTY ordering violation: events=\(client.ptyEvents)")
    }

    _ = dispatch(.controlJ, isControlOnly: true, fallbackText: "\n")
    guard postedDeleteCount == 2 else {
        throw CLIError.message("\(mode.label) expected 2 posted deletes for 'x' (+ placeholder), got \(postedDeleteCount)")
    }
    for _ in 0..<postedDeleteCount {
        _ = dispatch(.backspace, isDelete: true)
    }
    client.beginEvent()
    let sentinel2 = engine.handle(.syntheticSentinel(keyUp: false))
    apply(sentinel2.effects)
    client.finishEvent(handled: sentinel2.handled)
    let esc2 = dispatch(.escape)
    _ = esc2
    guard client.remoteLine == "git push しておいてx", client.marked.isEmpty else {
        throw CLIError.message("\(mode.label) Esc restore failed: line='\(client.remoteLine)' marked='\(client.marked)'")
    }
    guard !client.ptyEvents.contains("KEY:\n") else {
        throw CLIError.message("\(mode.label) leaked newline during Esc check: events=\(client.ptyEvents)")
    }

    _ = dispatch(.character(".", modifiers: []), fallbackText: ".")
    _ = dispatch(.controlJ, isControlOnly: true, fallbackText: "\n")
    guard postedDeleteCount == 2 else {
        throw CLIError.message("\(mode.label) expected 2 posted deletes for '.', got \(postedDeleteCount)")
    }
    for _ in 0..<postedDeleteCount {
        _ = dispatch(.backspace, isDelete: true)
    }
    client.beginEvent()
    let periodSentinel = engine.handle(.syntheticSentinel(keyUp: false))
    apply(periodSentinel.effects)
    client.finishEvent(handled: periodSentinel.handled)
    _ = dispatch(.returnKey)
    guard client.remoteLine == "git push しておいてx。" else {
        throw CLIError.message("\(mode.label) standalone '.' conversion failed: got '\(client.remoteLine)'")
    }

    for ch in "shiteoite" {
        _ = dispatch(.character(ch, modifiers: []), fallbackText: String(ch))
    }
    _ = dispatch(.controlJ, isControlOnly: true, fallbackText: "\n")
    for _ in 0..<postedDeleteCount {
        _ = dispatch(.backspace, isDelete: true)
    }
    client.beginEvent()
    let phraseSentinel = engine.handle(.syntheticSentinel(keyUp: false))
    apply(phraseSentinel.effects)
    client.finishEvent(handled: phraseSentinel.handled)
    _ = dispatch(.character(".", modifiers: []), fallbackText: ".")
    _ = dispatch(.controlJ, isControlOnly: true, fallbackText: "\n")
    guard postedDeleteCount == 2 else {
        throw CLIError.message("\(mode.label) expected 2 posted deletes for auto-committed '.', got \(postedDeleteCount)")
    }
    for _ in 0..<postedDeleteCount {
        _ = dispatch(.backspace, isDelete: true)
    }
    client.beginEvent()
    let autoPeriodSentinel = engine.handle(.syntheticSentinel(keyUp: false))
    apply(autoPeriodSentinel.effects)
    client.finishEvent(handled: autoPeriodSentinel.handled)
    _ = dispatch(.returnKey)
    guard client.remoteLine == "git push しておいてx。しておいて。" else {
        throw CLIError.message("\(mode.label) auto-commit '.' conversion failed: got '\(client.remoteLine)'")
    }
}

@MainActor
private func verifyUntrustedRexNoNewlineLeak(provider: KanaKanjiConversionProvider) throws {
    let client = SimulatedRexClient(mode: .rexHandleEvent, frame: NSRect(x: 0, y: 0, width: 400, height: 100))
    let engine = InputSessionEngine(
        conversionProvider: provider,
        queryClient: { _ in
            ClientQueryContext(
                bundleIdentifier: SimulatedRexClient.Mode.rexHandleEvent.bundleIdentifier,
                selectedRangeLocation: nil,
                selectedRangeLength: 0,
                precedingText: nil,
                leftContext: ""
            )
        },
        isAccessibilityTrusted: { false }
    )

    for ch in "test" {
        client.beginEvent()
        let out = engine.handle(.character(ch, modifiers: []))
        client.finishEvent(handled: out.handled, fallbackText: String(ch))
    }

    client.beginEvent()
    let trigger = engine.handle(.controlJ)
    for effect in trigger.effects {
        if case .setMarkedText(let text, _) = effect {
            client.setMarkedText(
                text,
                selectedRange: NSRange(location: text.utf16.count, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0)
            )
        }
    }
    client.finishEvent(handled: trigger.handled, isControlOnly: true, fallbackText: "\n")

    guard !client.ptyEvents.contains("KEY:\n"), client.marked.isEmpty else {
        throw CLIError.message("Untrusted Rex Ctrl+J leaked newline or left marked text: marked='\(client.marked)' events=\(client.ptyEvents)")
    }
}

@MainActor
func runE2EVerify() throws {
    _ = NSApplication.shared
    let provider = KanaKanjiConversionProvider(learningDirectoryURL: nil)
    provider.warmUp()

    let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
    let cocoaEngine = InputSessionEngine(
        conversionProvider: provider,
        queryClient: { buffer in
            let sel = textView.selectedRange()
            let len = min(sel.location, buffer.utf16Count + 40)
            let range = NSRange(location: sel.location - len, length: len)
            let preceding = (textView.string as NSString).substring(with: range)
            return ClientQueryContext(
                bundleIdentifier: "com.apple.TextEdit",
                selectedRangeLocation: sel.location,
                selectedRangeLength: sel.length,
                precedingText: preceding,
                leftContext: ""
            )
        },
        isAccessibilityTrusted: { true }
    )

    func applyCocoa(_ effects: [EngineEffect]) {
        for effect in effects {
            switch effect {
            case .setMarkedText(let text, let replacement):
                let range = replacement.map { NSRange(location: $0.location, length: $0.length) }
                    ?? NSRange(location: NSNotFound, length: NSNotFound)
                textView.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0), replacementRange: range)
            case .insertText(let text):
                textView.insertText(text, replacementRange: NSRange(location: NSNotFound, length: NSNotFound))
            case .replayQueuedEvent(let ev):
                applyCocoa(cocoaEngine.handle(ev).effects)
            default:
                break
            }
        }
    }

    func typeCocoa(_ text: String) {
        for ch in text {
            let ev: ImoEvent = ch == " " ? .space(shift: false) : .character(ch, modifiers: [])
            let out = cocoaEngine.handle(ev)
            applyCocoa(out.effects)
            if !out.handled {
                textView.insertText(String(ch), replacementRange: NSRange(location: NSNotFound, length: NSNotFound))
            }
        }
    }

    typeCocoa("git push shiteoite")
    let cocoaTrigger = cocoaEngine.handle(.controlJ)
    applyCocoa(cocoaTrigger.effects)
    guard textView.string == "git push しておいて" else {
        throw CLIError.message("Cocoa replacement failed: expected 'git push しておいて', got '\(textView.string)'")
    }
    guard textView.hasMarkedText() else {
        throw CLIError.message("Cocoa view expected active marked text after Ctrl+J")
    }

    let nextCand = cocoaEngine.handle(.space(shift: false))
    applyCocoa(nextCand.effects)
    let afterNext = textView.string
    let prevCand = cocoaEngine.handle(.space(shift: true))
    applyCocoa(prevCand.effects)
    guard textView.string == "git push しておいて" && afterNext != textView.string else {
        throw CLIError.message("Cocoa candidate cycling failed: afterNext='\(afterNext)', afterPrev='\(textView.string)'")
    }

    let autoCommit = cocoaEngine.handle(.character("a", modifiers: []))
    applyCocoa(autoCommit.effects)
    guard autoCommit.handled, textView.string == "git push しておいてa", cocoaEngine.buffer.text == "a" else {
        throw CLIError.message("Cocoa auto-commit failed: handled=\(autoCommit.handled) text='\(textView.string)' buffer='\(cocoaEngine.buffer.text)'")
    }

    let escCancelTrigger = cocoaEngine.handle(.controlJ)
    applyCocoa(escCancelTrigger.effects)
    let escOut = cocoaEngine.handle(.escape)
    applyCocoa(escOut.effects)
    guard textView.string == "git push しておいてa" else {
        throw CLIError.message("Cocoa Esc cancel failed: expected 'git push しておいてa', got '\(textView.string)'")
    }

    typeCocoa(".")
    let cocoaPeriod = cocoaEngine.handle(.controlJ)
    applyCocoa(cocoaPeriod.effects)
    guard textView.string == "git push しておいてa。" else {
        throw CLIError.message("Cocoa standalone '.' conversion failed: got '\(textView.string)'")
    }
    applyCocoa(cocoaEngine.handle(.returnKey).effects)

    typeCocoa("shiteoite")
    applyCocoa(cocoaEngine.handle(.controlJ).effects)
    applyCocoa(cocoaEngine.handle(.character(".", modifiers: [])).effects)
    applyCocoa(cocoaEngine.handle(.controlJ).effects)
    guard textView.string == "git push しておいてa。しておいて。" else {
        throw CLIError.message("Cocoa auto-commit '.' conversion failed: got '\(textView.string)'")
    }
    applyCocoa(cocoaEngine.handle(.returnKey).effects)
    print("[OK] Cocoa NSTextView E2E: replacementRange, Space/Shift+Space, auto-commit, Esc cancel, standalone '.'")

    try verifyTerminalE2E(mode: .rexHandleEvent, provider: provider)
    try verifyTerminalE2E(mode: .ghosttyInterpretKeyEvents, provider: provider)
    try verifyUntrustedRexNoNewlineLeak(provider: provider)
    guard IMKInputController.instancesRespond(to: Selector(("activateServer:"))) else {
        throw CLIError.message("Expected IMKInputController to respond to activateServer:")
    }
    guard IMKInputController.instancesRespond(to: Selector(("deactivateServer:"))) else {
        throw CLIError.message("Expected IMKInputController to respond to deactivateServer:")
    }
    guard IMKInputController.instancesRespond(to: Selector(("hidePalettes"))) else {
        throw CLIError.message("Expected IMKInputController to respond to hidePalettes")
    }
    guard !IMKInputController.instancesRespond(to: Selector(("commitComposition:"))) else {
        throw CLIError.message("Expected IMKInputController not to implement commitComposition: on superclass")
    }

    print("[OK] Rex/Ghostty PTY E2E: placeholder suppresses Ctrl+J newline, N+1 deletes, queued key replay, Esc restore, untrusted guard, standalone '.'")
}

func main() -> Int32 {
    let args = Array(CommandLine.arguments.dropFirst())
    guard let command = args.first else {
        print("Usage: ImoCtl <generate-icon|register|doctor|e2e-verify> [args...]")
        return 1
    }

    do {
        switch command {
        case "generate-icon":
            guard args.count >= 2 else {
                throw CLIError.message("Usage: ImoCtl generate-icon <output.tiff>")
            }
            try runGenerateIcon(outputPath: args[1])
            return 0

        case "register":
            guard args.count >= 2 else {
                throw CLIError.message("Usage: ImoCtl register <path-to-Imo.app> [--select]")
            }
            let shouldSelect = args.contains("--select")
            try runRegister(appPath: args[1], selectAfterEnable: shouldSelect)
            return 0

        case "doctor":
            return runDoctor()

        case "e2e-verify":
            let error = MainActor.assumeIsolated { () -> Error? in
                do {
                    try runE2EVerify()
                    return nil
                } catch {
                    return error
                }
            }
            if let error {
                fputs("ERROR: \(error)\n", stderr)
                return 1
            }
            return 0

        default:
            throw CLIError.message("Unknown command: \(command)")
        }
    } catch {
        fputs("ERROR: \(error)\n", stderr)
        return 1
    }
}

exit(main())
