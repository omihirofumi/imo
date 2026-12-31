import AppKit
import ApplicationServices
import Carbon
import Darwin
import Foundation
import ImoCore
import InputMethodKit

private let appBundleID = "io.github.omihirofumi.inputmethod.Imo"
private let inputModeID = "io.github.omihirofumi.inputmethod.Imo.Ascii"
private let canonicalInstalledAppPath = "/Library/Input Methods/Imo.app"
private let lsregisterPath = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
private let hitoolboxFrameworkPath = "/System/Library/Frameworks/Carbon.framework/Versions/A/Frameworks/HIToolbox.framework/Versions/A/HIToolbox"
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

private func loadHIToolboxSymbol<T>(_ name: String, as type: T.Type) -> T? {
    guard let handle = dlopen(hitoolboxFrameworkPath, RTLD_LAZY | RTLD_NOLOAD)
            ?? dlopen(hitoolboxFrameworkPath, RTLD_LAZY),
          let sym = dlsym(handle, name)
    else {
        return nil
    }
    return unsafeBitCast(sym, to: T.self)
}

private func inputSourceID(of source: TISInputSource) -> String? {
    guard let rawID = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else {
        return nil
    }
    return Unmanaged<CFString>.fromOpaque(rawID).takeUnretainedValue() as String
}

private func isInputSourceEnabled(_ source: TISInputSource) -> Bool {
    guard let rawPtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsEnabled) else {
        return false
    }
    return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(rawPtr).takeUnretainedValue())
}

private func isInputSourceASCIICapable(_ source: TISInputSource) -> Bool {
    guard let rawPtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsASCIICapable) else {
        return false
    }
    return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(rawPtr).takeUnretainedValue())
}

private func touchBundleForTISCacheInvalidation(_ appURL: URL) {
    // HIToolbox's IntlFC cache skips re-reading Info.plist when bundle mtimes do not advance (e.g. Nix epoch timestamps).
    let now = Date()
    let infoPlistURL = appURL.appendingPathComponent("Contents/Info.plist")
    let paths = [
        infoPlistURL.path,
        appURL.path,
        appURL.deletingLastPathComponent().path,
    ]
    for path in paths {
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: path)
    }
}

private func enableInputSourceAuthoritatively(_ source: TISInputSource) -> OSStatus {
    // TISEnableInputSource (options = 0) redirects third-party IMs to Keyboard-Settings.extension without updating UIOrder, whereas option bit 1 (2) runs HIToolbox's authoritative enable path.
    typealias EnableWithOptionsFn = @convention(c) (TISInputSource, Int) -> OSStatus
    if let fn = loadHIToolboxSymbol("TISEnableInputSourceWithOptions", as: EnableWithOptionsFn.self) {
        return fn(source, 2)
    }
    return TISEnableInputSource(source)
}

private func copySelectableInputSourceIDsInUIOrder() -> [String]? {
    typealias CopyUIOrderFn = @convention(c) () -> Unmanaged<CFArray>?
    guard let fn = loadHIToolboxSymbol("_TSMCopySelectableInputSourcesInUIOrder", as: CopyUIOrderFn.self),
          let array = fn()?.takeRetainedValue()
    else {
        return nil
    }
    var ids: [String] = []
    let count = CFArrayGetCount(array)
    ids.reserveCapacity(count)
    for index in 0..<count {
        guard let rawPtr = CFArrayGetValueAtIndex(array, index) else { continue }
        let source = Unmanaged<TISInputSource>.fromOpaque(rawPtr).takeUnretainedValue()
        if let id = inputSourceID(of: source) {
            ids.append(id)
        }
    }
    return ids
}

private func copySecureInputSourceIDs() -> [String]? {
    // TISCreateSecureKeyboardInputSourceList is exported by HIToolbox but omitted from Swift's Carbon overlay headers.
    typealias CreateSecureListFn = @convention(c) () -> Unmanaged<CFArray>?
    guard let fn = loadHIToolboxSymbol("TISCreateSecureKeyboardInputSourceList", as: CreateSecureListFn.self),
          let array = fn()?.takeRetainedValue()
    else {
        return nil
    }
    var ids: [String] = []
    let count = CFArrayGetCount(array)
    ids.reserveCapacity(count)
    for index in 0..<count {
        guard let rawPtr = CFArrayGetValueAtIndex(array, index) else { continue }
        let source = Unmanaged<TISInputSource>.fromOpaque(rawPtr).takeUnretainedValue()
        if let id = inputSourceID(of: source) {
            ids.append(id)
        }
    }
    return ids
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
    touchBundleForTISCacheInvalidation(appURL)

    let registerStatus = TISRegisterInputSource(appURL as CFURL)
    if registerStatus != noErr {
        throw CLIError.message("TISRegisterInputSource failed with OSStatus \(registerStatus)")
    }
    print("TISRegisterInputSource OK: \(appURL.path)")

    var bundleSource: TISInputSource?
    var modeSource: TISInputSource?
    for attempt in 0..<5 {
        let bundleFilter = [kTISPropertyInputSourceID as String: appBundleID] as CFDictionary
        let modeFilter = [kTISPropertyInputSourceID as String: inputModeID] as CFDictionary
        if let list = TISCreateInputSourceList(bundleFilter, true)?.takeRetainedValue() as? [TISInputSource] {
            bundleSource = list.first
        }
        if let list = TISCreateInputSourceList(modeFilter, true)?.takeRetainedValue() as? [TISInputSource] {
            modeSource = list.first
        }
        if bundleSource != nil && modeSource != nil {
            break
        }
        if attempt < 4 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
    }

    guard let modeSource else {
        throw CLIError.message("Registered bundle but could not find input source \(inputModeID)")
    }

    let inUIOrderBefore = copySelectableInputSourceIDsInUIOrder()?.contains(inputModeID) ?? false
    if !inUIOrderBefore && (isInputSourceEnabled(modeSource) || (bundleSource.map(isInputSourceEnabled) ?? false)) {
        _ = TISDisableInputSource(modeSource)
        if let bundleSource {
            _ = TISDisableInputSource(bundleSource)
        }
    }

    if let bundleSource {
        let bundleStatus = enableInputSourceAuthoritatively(bundleSource)
        if bundleStatus == noErr {
            print("TISEnableInputSourceWithOptions OK: \(appBundleID)")
        } else {
            print("TISEnableInputSourceWithOptions returned OSStatus \(bundleStatus) for \(appBundleID)")
        }
    }

    let modeStatus = enableInputSourceAuthoritatively(modeSource)
    guard modeStatus == noErr else {
        throw CLIError.message("TISEnableInputSourceWithOptions failed for \(inputModeID) with OSStatus \(modeStatus)")
    }
    let secureCapable = copySecureInputSourceIDs()?.contains(inputModeID) ?? false
    print("TISEnableInputSourceWithOptions OK: \(inputModeID) (asciiCapable=\(isInputSourceASCIICapable(modeSource)), secureCapable=\(secureCapable))")
    if !appURL.path.hasPrefix("/Library/Input Methods/") {
        print("[WARN] Bundle is outside /Library/Input Methods; macOS Secure Event Input will switch away to ABC on password fields")
    }

    var finalUIOrder: [String]?
    for attempt in 0..<10 {
        finalUIOrder = copySelectableInputSourceIDsInUIOrder()
        if finalUIOrder?.contains(inputModeID) == true {
            break
        }
        if attempt < 9 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
    }
    if let finalUIOrder, !finalUIOrder.contains(inputModeID) {
        throw CLIError.message("Input source \(inputModeID) missing from selectable UIOrder list")
    }

    if selectAfterEnable {
        let selectStatus = TISSelectInputSource(modeSource)
        guard selectStatus == noErr else {
            throw CLIError.message("TISSelectInputSource failed for \(inputModeID) with OSStatus \(selectStatus)")
        }
        print("TISSelectInputSource OK: \(inputModeID)")
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
    }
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
    let installedAppURL = URL(fileURLWithPath: canonicalInstalledAppPath, isDirectory: true)
    let legacyUserAppURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Input Methods/Imo.app", isDirectory: true)

    print("=== Imo Doctor ===")

    if FileManager.default.fileExists(atPath: legacyUserAppURL.path) {
        print("[FAIL] Legacy user bundle present (must be removed so HIToolbox uses /Library/Input Methods/Imo.app): \(legacyUserAppURL.path)")
        hasFailure = true
    }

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
    let thirdPartyPrefs = shellOutput("/usr/bin/defaults", ["read", "com.apple.inputsources", "AppleEnabledThirdPartyInputSources"])
    let hitoolboxPrefs = shellOutput("/usr/bin/defaults", ["read", "com.apple.HIToolbox", "AppleEnabledInputSources"])
    let inEnabledPrefs = (thirdPartyPrefs.status == 0 && thirdPartyPrefs.output.contains(inputModeID))
        || (hitoolboxPrefs.status == 0 && hitoolboxPrefs.output.contains(inputModeID))
    let inUIOrder = copySelectableInputSourceIDsInUIOrder()?.contains(inputModeID) ?? false
    let secureCapable = copySecureInputSourceIDs()?.contains(inputModeID) ?? false

    if let list = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource],
       let source = list.first
    {
        let enabled = isInputSourceEnabled(source)
        let asciiCapable = isInputSourceASCIICapable(source)
        if enabled && !activeList.isEmpty && inEnabledPrefs && inUIOrder && asciiCapable && secureCapable {
            print("[OK] TIS input source registered & enabled in menu bar (inEnabledPrefs=true, inUIOrder=true, asciiCapable=true, secureCapable=true): \(inputModeID)")
        } else {
            print("[FAIL] TIS input source incomplete (enabled=\(enabled), activeList=\(!activeList.isEmpty), inEnabledPrefs=\(inEnabledPrefs), inUIOrder=\(inUIOrder), asciiCapable=\(asciiCapable), secureCapable=\(secureCapable)): \(inputModeID)")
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

    let dictStore = UserDictionaryStore()
    if FileManager.default.fileExists(atPath: dictStore.fileURL.path) {
        let snapshot = dictStore.load()
        if snapshot.warnings.isEmpty {
            print("[OK] User dictionary: \(dictStore.fileURL.path) (\(snapshot.entries.count) entries)")
        } else {
            print("[WARN] User dictionary has \(snapshot.warnings.count) malformed line(s): \(dictStore.fileURL.path) (\(snapshot.entries.count) valid entries)")
        }
    } else {
        print("[OK] User dictionary: \(dictStore.fileURL.path) (not created yet)")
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
            case .setMarkedSegments(let segments, _):
                let joined = segments.map(\.text).joined()
                client.setMarkedText(
                    joined,
                    selectedRange: NSRange(location: joined.utf16.count, length: 0),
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
    guard engine.buffer.text == "x" else {
        throw CLIError.message("\(mode.label) Esc restore buffer failed: expected 'x', got '\(engine.buffer.text)'")
    }
    guard !client.ptyEvents.contains("KEY:\n") else {
        throw CLIError.message("\(mode.label) leaked newline during Esc check: events=\(client.ptyEvents)")
    }
    _ = engine.handle(.escape)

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

    _ = dispatch(.character(".", modifiers: []), fallbackText: ".")
    _ = dispatch(.controlJ, isControlOnly: true, fallbackText: "\n")
    for _ in 0..<postedDeleteCount {
        _ = dispatch(.backspace, isDelete: true)
    }
    client.beginEvent()
    let digitSelectSentinel = engine.handle(.syntheticSentinel(keyUp: false))
    apply(digitSelectSentinel.effects)
    client.finishEvent(handled: digitSelectSentinel.handled)
    _ = dispatch(.character("2", modifiers: []), fallbackText: "2")
    guard client.remoteLine == "git push しておいてx。しておいて。．" else {
        throw CLIError.message("\(mode.label) digit '2' selection failed: got '\(client.remoteLine)'")
    }

    for ch in "shiteoita" {
        _ = dispatch(.character(ch, modifiers: []), fallbackText: String(ch))
    }
    _ = dispatch(.controlJ, isControlOnly: true, fallbackText: "\n")
    guard postedDeleteCount == 10 else {
        throw CLIError.message("\(mode.label) expected 10 posted deletes for 'shiteoita', got \(postedDeleteCount)")
    }
    for _ in 0..<postedDeleteCount {
        _ = dispatch(.backspace, isDelete: true)
    }
    client.beginEvent()
    let cancelEditSentinel1 = engine.handle(.syntheticSentinel(keyUp: false))
    apply(cancelEditSentinel1.effects)
    client.finishEvent(handled: cancelEditSentinel1.handled)
    _ = dispatch(.escape)
    guard client.remoteLine.hasSuffix("shiteoita"), engine.buffer.text == "shiteoita" else {
        throw CLIError.message("\(mode.label) Esc cancel-edit restore failed: line='\(client.remoteLine)' buffer='\(engine.buffer.text)'")
    }
    _ = dispatch(.backspace, isDelete: true)
    _ = dispatch(.backspace, isDelete: true)
    for ch in "te" {
        _ = dispatch(.character(ch, modifiers: []), fallbackText: String(ch))
    }
    _ = dispatch(.controlJ, isControlOnly: true, fallbackText: "\n")
    guard postedDeleteCount == 10 else {
        throw CLIError.message("\(mode.label) expected 10 posted deletes for 'shiteoite', got \(postedDeleteCount)")
    }
    for _ in 0..<postedDeleteCount {
        _ = dispatch(.backspace, isDelete: true)
    }
    client.beginEvent()
    let cancelEditSentinel2 = engine.handle(.syntheticSentinel(keyUp: false))
    apply(cancelEditSentinel2.effects)
    client.finishEvent(handled: cancelEditSentinel2.handled)
    _ = dispatch(.returnKey)
    guard client.remoteLine.hasSuffix("しておいて") else {
        throw CLIError.message("\(mode.label) cancel-edit reconvert failed: expected suffix 'しておいて', got '\(client.remoteLine)'")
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
private func verifyUserDictionaryE2E() throws {
    let tempURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("imo-e2e-dict-\(UUID().uuidString).tsv", isDirectory: false)
    defer {
        try? FileManager.default.removeItem(at: tempURL)
    }

    let store = UserDictionaryStore(fileURL: tempURL)
    try store.add(try UserDictionaryEntry(reading: "ぷるりくえすと", word: "PullRequest", partOfSpeech: .properNoun))
    try store.add(try UserDictionaryEntry(reading: "いも", word: "Imo", partOfSpeech: .properNoun))
    try store.add(try UserDictionaryEntry(reading: "ghq", word: "~/ghq", partOfSpeech: .symbol))

    let provider = KanaKanjiConversionProvider(learningDirectoryURL: nil, userDictionaryURL: tempURL)
    let engine = InputSessionEngine(
        conversionProvider: provider,
        queryClient: { buffer in
            ClientQueryContext(
                bundleIdentifier: "com.apple.TextEdit",
                selectedRangeLocation: buffer.utf16Count,
                selectedRangeLength: 0,
                precedingText: buffer.text,
                leftContext: ""
            )
        },
        isAccessibilityTrusted: { true },
        registerUserWord: { reading, word in
            let entry = try UserDictionaryEntry(reading: reading, word: word)
            try store.add(entry)
        }
    )

    func convertViaEngine(_ romaji: String) -> String? {
        for ch in romaji {
            _ = engine.handle(.character(ch, modifiers: []))
        }
        let trigger = engine.handle(.controlJ)
        var topCandidate: String?
        for effect in trigger.effects {
            if case .setMarkedText(let text, _) = effect {
                topCandidate = text
            }
        }
        _ = engine.handle(.cancelComposition)
        return topCandidate
    }

    guard let imoResult = convertViaEngine("imo"), imoResult == "Imo" else {
        throw CLIError.message("User dictionary E2E failed for 'imo': expected 'Imo'")
    }
    guard let ghqResult = convertViaEngine("ghq"), ghqResult == "~/ghq" else {
        throw CLIError.message("User dictionary E2E failed for 'ghq': expected '~/ghq'")
    }
    guard let nameResult = convertViaEngine("pururikuesutodesu"), nameResult == "PullRequestです" else {
        throw CLIError.message("User dictionary E2E failed for 'pururikuesutodesu': expected 'PullRequestです'")
    }

    try store.add(try UserDictionaryEntry(reading: "ぷるりく", word: "Pull Request"))
    guard let reloaded = convertViaEngine("pururiku"), reloaded == "Pull Request" else {
        throw CLIError.message("User dictionary live reload E2E failed for 'pururiku': expected 'Pull Request'")
    }

    for ch in "mogu" {
        _ = engine.handle(.character(ch, modifiers: []))
    }
    _ = engine.handle(.controlJ)
    _ = engine.handle(.controlR)
    for ch in "shiteoite" {
        _ = engine.handle(.character(ch, modifiers: []))
    }
    _ = engine.handle(.controlJ)
    _ = engine.handle(.returnKey)
    _ = engine.handle(.returnKey)
    guard let skkRegistered = convertViaEngine("mogu"), skkRegistered == "しておいて" else {
        throw CLIError.message("SKK Ctrl+R inline registration E2E failed")
    }

    for ch in "tako" {
        _ = engine.handle(.character(ch, modifiers: []))
    }
    _ = engine.handle(.controlJ)
    guard case .composing(let takoSession) = engine.state else {
        throw CLIError.message("Expected composing state for SKK end-of-candidates check")
    }
    for _ in 0..<takoSession.candidates.count {
        _ = engine.handle(.space(shift: false))
    }
    guard case .registering = engine.state else {
        throw CLIError.message("Expected cycling past last candidate to enter .registering")
    }
    for ch in "Tako焼き" {
        _ = engine.handle(.character(ch, modifiers: ch.isUppercase ? [.shift] : []))
    }
    let skkCommit = engine.handle(.returnKey)
    guard skkCommit.effects.contains(.insertText("Tako焼き")) else {
        throw CLIError.message("SKK end-of-candidates commit failed")
    }
    guard let reloadedTako = convertViaEngine("tako"), reloadedTako == "Tako焼き" else {
        throw CLIError.message("SKK end-of-candidates persisted word was not prioritized on reload")
    }

    print("[OK] User dictionary E2E: exact priority, ASCII abbreviation, multi-clause LOUDS, live reload, SKK inline registration")
}

private func runDictCommand(_ args: [String]) throws {
    guard let subcommand = args.first else {
        throw CLIError.message("Usage: ImoCtl dict <path|list|add|remove> [args...] [--file <path>]")
    }

    var fileURL = UserDictionaryStore.defaultFileURL()
    var posRaw: String?
    var positionals: [String] = []
    var index = 1
    while index < args.count {
        let arg = args[index]
        switch arg {
        case "--file":
            guard index + 1 < args.count else {
                throw CLIError.message("Missing value for --file")
            }
            let raw = (args[index + 1] as NSString).expandingTildeInPath
            fileURL = URL(fileURLWithPath: raw, isDirectory: false)
            index += 2
        case "--pos":
            guard index + 1 < args.count else {
                throw CLIError.message("Missing value for --pos")
            }
            posRaw = args[index + 1]
            index += 2
        default:
            if arg.hasPrefix("-") && subcommand != "add" && subcommand != "remove" {
                throw CLIError.message("Unknown option: \(arg)")
            }
            positionals.append(arg)
            index += 1
        }
    }

    let store = UserDictionaryStore(fileURL: fileURL)

    switch subcommand {
    case "path":
        guard positionals.isEmpty else {
            throw CLIError.message("Usage: ImoCtl dict path [--file <path>]")
        }
        print(store.fileURL.path)

    case "list":
        guard positionals.isEmpty else {
            throw CLIError.message("Usage: ImoCtl dict list [--file <path>]")
        }
        let snapshot = store.load()
        for entry in snapshot.entries {
            print("\(entry.reading)\t\(entry.word)\t\(entry.partOfSpeech.rawValue)")
        }
        for warning in snapshot.warnings {
            fputs("WARN line \(warning.lineNumber): \(warning.message)\n", stderr)
        }

    case "add":
        guard positionals.count == 2 else {
            throw CLIError.message("Usage: ImoCtl dict add <reading> <word> [--pos <pos>] [--file <path>]")
        }
        let pos: UserDictionaryPartOfSpeech
        if let posRaw {
            guard let parsed = UserDictionaryPartOfSpeech.parse(posRaw) else {
                throw UserDictionaryError.invalidPartOfSpeech(posRaw)
            }
            pos = parsed
        } else {
            pos = .properNoun
        }
        let entry = try UserDictionaryEntry(reading: positionals[0], word: positionals[1], partOfSpeech: pos)
        let changed = try store.add(entry)
        let label = changed ? "Added" : "Unchanged"
        print("\(label): \(entry.reading)\t\(entry.word)\t\(entry.partOfSpeech.rawValue)")

    case "remove":
        guard positionals.count == 1 || positionals.count == 2 else {
            throw CLIError.message("Usage: ImoCtl dict remove <reading> [<word>] [--file <path>]")
        }
        let targetWord = positionals.count == 2 ? positionals[1] : nil
        let removed = try store.remove(reading: positionals[0], word: targetWord)
        for entry in removed {
            print("Removed: \(entry.reading)\t\(entry.word)\t\(entry.partOfSpeech.rawValue)")
        }

    default:
        throw CLIError.message("Unknown dict subcommand: \(subcommand)")
    }
}

@MainActor
func runE2EVerify() throws {
    _ = NSApplication.shared
    let provider = KanaKanjiConversionProvider(learningDirectoryURL: nil, userDictionaryURL: nil)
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

    var lastMarkedAttributed: NSAttributedString?
    func applyCocoa(_ effects: [EngineEffect]) {
        for effect in effects {
            switch effect {
            case .setMarkedText(let text, let replacement):
                lastMarkedAttributed = nil
                let range = replacement.map { NSRange(location: $0.location, length: $0.length) }
                    ?? NSRange(location: NSNotFound, length: NSNotFound)
                textView.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0), replacementRange: range)
            case .setMarkedSegments(let segments, let replacement):
                let attributed = NSMutableAttributedString()
                var focusedLocation: Int?
                for (index, segment) in segments.enumerated() where !segment.text.isEmpty {
                    if segment.isFocused && focusedLocation == nil {
                        focusedLocation = attributed.length
                    }
                    let style = segment.isFocused ? NSUnderlineStyle.thick.rawValue : NSUnderlineStyle.single.rawValue
                    attributed.append(NSAttributedString(
                        string: segment.text,
                        attributes: [
                            .underlineStyle: style,
                            .markedClauseSegment: index,
                        ]
                    ))
                }
                lastMarkedAttributed = attributed
                let range = replacement.map { NSRange(location: $0.location, length: $0.length) }
                    ?? NSRange(location: NSNotFound, length: NSNotFound)
                textView.setMarkedText(
                    attributed,
                    selectedRange: NSRange(location: focusedLocation ?? attributed.length, length: 0),
                    replacementRange: range
                )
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
    guard textView.string == "git push しておいてa", cocoaEngine.buffer.text == "a" else {
        throw CLIError.message("Cocoa Esc cancel failed: expected 'git push しておいてa' with buffer 'a', got '\(textView.string)' buffer='\(cocoaEngine.buffer.text)'")
    }
    _ = cocoaEngine.handle(.escape)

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

    typeCocoa(".")
    applyCocoa(cocoaEngine.handle(.controlJ).effects)
    let digitSelect = cocoaEngine.handle(.character("2", modifiers: []))
    applyCocoa(digitSelect.effects)
    guard digitSelect.handled, textView.string == "git push しておいてa。しておいて。．", cocoaEngine.buffer.isEmpty else {
        throw CLIError.message("Cocoa digit '2' selection failed: handled=\(digitSelect.handled) text='\(textView.string)' buffer='\(cocoaEngine.buffer.text)'")
    }

    typeCocoa("meritto")
    applyCocoa(cocoaEngine.handle(.controlJ).effects)
    applyCocoa(cocoaEngine.handle(.controlK).effects)
    guard textView.string.hasSuffix("メリット") else {
        throw CLIError.message("Cocoa Ctrl+K katakana failed: text='\(textView.string)'")
    }
    applyCocoa(cocoaEngine.handle(.returnKey).effects)

    typeCocoa("mainburanchi")
    applyCocoa(cocoaEngine.handle(.controlJ).effects)
    for _ in 0..<4 {
        applyCocoa(cocoaEngine.handle(.optionRightArrow).effects)
    }
    guard textView.string.hasSuffix("mainブランチ") || textView.string.hasSuffix("mainbranch") else {
        throw CLIError.message("Cocoa Option+Right prefix split failed: text='\(textView.string)'")
    }
    let markedRange = textView.markedRange()
    guard textView.selectedRange().location == markedRange.location + 4 else {
        throw CLIError.message("Cocoa focused segment selection mismatch: selected=\(textView.selectedRange()) marked=\(markedRange)")
    }
    let firstUnderline = lastMarkedAttributed?.attribute(.underlineStyle, at: 0, effectiveRange: nil) as? Int
    let lastUnderline = lastMarkedAttributed?.attribute(.underlineStyle, at: max(0, (lastMarkedAttributed?.length ?? 1) - 1), effectiveRange: nil) as? Int
    guard firstUnderline == NSUnderlineStyle.single.rawValue && lastUnderline == NSUnderlineStyle.thick.rawValue else {
        throw CLIError.message("Cocoa multi-segment underline mismatch: first=\(String(describing: firstUnderline)) last=\(String(describing: lastUnderline))")
    }
    applyCocoa(cocoaEngine.handle(.returnKey).effects)

    typeCocoa("henkan")
    applyCocoa(cocoaEngine.handle(.controlJ).effects)
    applyCocoa(cocoaEngine.handle(.shiftLeftArrow).effects)
    applyCocoa(cocoaEngine.handle(.shiftLeftArrow).effects)
    applyCocoa(cocoaEngine.handle(.rightArrow).effects)
    applyCocoa(cocoaEngine.handle(.controlK).effects)
    applyCocoa(cocoaEngine.handle(.returnKey).effects)
    guard textView.string.hasSuffix("カン") else {
        throw CLIError.message("Cocoa Shift+Left + Right + Ctrl+K clause split failed: text='\(textView.string)'")
    }

    typeCocoa("shiteoita")
    applyCocoa(cocoaEngine.handle(.controlJ).effects)
    applyCocoa(cocoaEngine.handle(.escape).effects)
    guard !textView.hasMarkedText(), cocoaEngine.buffer.text == "shiteoita" else {
        throw CLIError.message("Cocoa Esc cancel-edit restore failed: marked=\(textView.hasMarkedText()) buffer='\(cocoaEngine.buffer.text)'")
    }
    for _ in 0..<2 {
        _ = cocoaEngine.handle(.backspace)
        textView.deleteBackward(nil)
    }
    typeCocoa("te")
    applyCocoa(cocoaEngine.handle(.controlJ).effects)
    applyCocoa(cocoaEngine.handle(.returnKey).effects)
    guard textView.string.hasSuffix("しておいて") else {
        throw CLIError.message("Cocoa cancel-edit reconvert failed: expected suffix 'しておいて', got '\(textView.string)'")
    }
    print("[OK] Cocoa NSTextView E2E: replacementRange, Space/Shift+Space, 1-9 select, auto-commit, Esc cancel, standalone '.', Ctrl+K, Option+Right, Shift+Left+Right")

    try verifyTerminalE2E(mode: .rexHandleEvent, provider: provider)
    try verifyTerminalE2E(mode: .ghosttyInterpretKeyEvents, provider: provider)
    try verifyUntrustedRexNoNewlineLeak(provider: provider)
    guard IMKInputController.instancesRespond(to: NSSelectorFromString("activateServer:")) else {
        throw CLIError.message("Expected IMKInputController to respond to activateServer:")
    }
    guard IMKInputController.instancesRespond(to: NSSelectorFromString("deactivateServer:")) else {
        throw CLIError.message("Expected IMKInputController to respond to deactivateServer:")
    }
    guard IMKInputController.instancesRespond(to: NSSelectorFromString("hidePalettes")) else {
        throw CLIError.message("Expected IMKInputController to respond to hidePalettes")
    }
    guard !IMKInputController.instancesRespond(to: NSSelectorFromString("commitComposition:")) else {
        throw CLIError.message("Expected IMKInputController not to implement commitComposition: on superclass")
    }

    print("[OK] Rex/Ghostty PTY E2E: placeholder suppresses Ctrl+J newline, N+1 deletes, queued key replay, 1-9 select, Esc restore, untrusted guard, standalone '.'")
    try verifyUppercaseAndHelixSuffixE2E(provider: provider)
    try verifyUserDictionaryE2E()
}

@MainActor
private func verifyUppercaseAndHelixSuffixE2E(provider: KanaKanjiConversionProvider) throws {
    let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
    var secureActive = false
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
        isAccessibilityTrusted: { true },
        isSecureInputActive: { secureActive }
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
            default:
                break
            }
        }
    }

    func typeCocoa(_ text: String) {
        for ch in text {
            let out = cocoaEngine.handle(.character(ch, modifiers: ch.isUppercase ? [.shift] : []))
            applyCocoa(out.effects)
            if !out.handled {
                textView.insertText(String(ch), replacementRange: NSRange(location: NSNotFound, length: NSNotFound))
            }
        }
    }

    typeCocoa("PRwo")
    applyCocoa(cocoaEngine.handle(.controlJ).effects)
    applyCocoa(cocoaEngine.handle(.returnKey).effects)
    guard textView.string == "PRを" else {
        throw CLIError.message("Uppercase E2E failed for 'PRwo': expected 'PRを', got '\(textView.string)'")
    }

    typeCocoa("aioeJ")
    _ = cocoaEngine.handle(.backspace)
    textView.deleteBackward(nil)
    applyCocoa(cocoaEngine.handle(.controlJ).effects)
    guard textView.string.hasSuffix("あいおえ") || cocoaEngine.buffer.isEmpty else {
        throw CLIError.message("Uppercase backspace E2E failed for 'aioeJ' -> BS -> 'aioe': got '\(textView.string)'")
    }
    guard case .composing(let aioeSession) = cocoaEngine.state, aioeSession.originalRomaji == "aioe" else {
        throw CLIError.message("Expected composing session for 'aioe' after deleting 'J'")
    }
    applyCocoa(cocoaEngine.handle(.returnKey).effects)

    secureActive = true
    for ch in "secret" {
        let out = cocoaEngine.handle(.character(ch, modifiers: []))
        guard !out.handled else {
            throw CLIError.message("Secure input must pass through '\(ch)'")
        }
    }
    let secureTrigger = cocoaEngine.handle(.controlJ)
    guard !secureTrigger.handled, cocoaEngine.buffer.isEmpty, cocoaEngine.state == .passthrough else {
        throw CLIError.message("Secure input must not record password text or trigger conversion")
    }
    secureActive = false

    let client = SimulatedRexClient(mode: .rexHandleEvent, frame: NSRect(x: 0, y: 0, width: 400, height: 100))
    let helixEngine = InputSessionEngine(
        conversionProvider: provider,
        queryClient: { _ in
            ClientQueryContext(
                bundleIdentifier: SimulatedRexClient.Mode.rexHandleEvent.bundleIdentifier,
                selectedRangeLocation: nil,
                selectedRangeLength: 0,
                precedingText: nil,
                leftContext: "",
                deferTerminalPrecedingTextQuery: true
            )
        },
        isAccessibilityTrusted: { true }
    )
    func applyHelix(_ effects: [EngineEffect]) {
        for effect in effects {
            switch effect {
            case .setMarkedText(let text, _):
                client.setMarkedText(
                    text,
                    selectedRange: NSRange(location: text.utf16.count, length: 0),
                    replacementRange: NSRange(location: NSNotFound, length: 0)
                )
            case .insertText(let text):
                client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            default:
                break
            }
        }
    }
    var postedDeleteCount = 0
    _ = helixEngine.handle(.character("i", modifiers: []))
    for ch in "aiue" {
        client.beginEvent()
        let out = helixEngine.handle(.character(ch, modifiers: []))
        applyHelix(out.effects)
        client.finishEvent(handled: out.handled, fallbackText: String(ch))
    }
    client.beginEvent()
    let helixTrigger = helixEngine.handle(.controlJ)
    applyHelix(helixTrigger.effects)
    client.finishEvent(handled: helixTrigger.handled, isControlOnly: true, fallbackText: "\n")
    guard client.marked == InputSessionEngine.terminalPlaceholderMarkedText,
          !client.ptyEvents.contains("KEY:\n")
    else {
        throw CLIError.message("Helix deferred Ctrl+J must set placeholder and suppress newline: marked='\(client.marked)' events=\(client.ptyEvents)")
    }
    let helixResolved = helixEngine.handle(.terminalPrecedingTextResolved(client.remoteLine))
    for effect in helixResolved.effects {
        if case .postTerminalDeletes(let count, let romaji) = effect {
            postedDeleteCount = count
            guard romaji == "aiue" else {
                throw CLIError.message("Helix suffix E2E expected trimmed romaji 'aiue', got '\(romaji)'")
            }
        }
    }
    guard postedDeleteCount == 5 else {
        throw CLIError.message("Helix suffix E2E expected 5 posted deletes (4 + placeholder), got \(postedDeleteCount)")
    }
    for _ in 0..<postedDeleteCount {
        client.beginEvent()
        let out = helixEngine.handle(.backspace)
        applyHelix(out.effects)
        client.finishEvent(handled: out.handled, isDelete: true)
    }
    client.beginEvent()
    let helixSentinel = helixEngine.handle(.syntheticSentinel(keyUp: false))
    applyHelix(helixSentinel.effects)
    client.finishEvent(handled: helixSentinel.handled)
    client.beginEvent()
    let helixCommit = helixEngine.handle(.returnKey)
    applyHelix(helixCommit.effects)
    client.finishEvent(handled: helixCommit.handled)
    guard client.remoteLine == "あいうえ" else {
        throw CLIError.message("Helix suffix E2E expected 'あいうえ', got '\(client.remoteLine)'")
    }
    print("[OK] Uppercase, Secure Input & Helix suffix E2E: PRwo->PRを, aioeJ+BS->aioe, secure passthrough, deferred iaiue->あいうえ (4 deletes)")
}

func main() -> Int32 {
    let args = Array(CommandLine.arguments.dropFirst())
    guard let command = args.first else {
        print("Usage: ImoCtl <generate-icon|register|doctor|e2e-verify|dict> [args...]")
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

        case "dict":
            try runDictCommand(Array(args.dropFirst()))
            return 0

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
