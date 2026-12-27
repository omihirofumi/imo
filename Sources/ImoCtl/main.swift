import AppKit
import ApplicationServices
import Carbon
import Foundation
import ImoCore

private let appBundleID = "io.github.omihirofumi.inputmethod.Imo"
private let inputModeID = "io.github.omihirofumi.inputmethod.Imo.Ascii"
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

func runRegister(appPath: String, selectAfterEnable: Bool) throws {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
    }
    let appURL = URL(fileURLWithPath: (appPath as NSString).expandingTildeInPath)
    guard FileManager.default.fileExists(atPath: appURL.path) else {
        throw CLIError.message("App bundle not found: \(appURL.path)")
    }

    let registerStatus = TISRegisterInputSource(appURL as CFURL)
    if registerStatus != noErr {
        throw CLIError.message("TISRegisterInputSource failed with OSStatus \(registerStatus)")
    }
    print("TISRegisterInputSource OK: \(appURL.path)")
    RunLoop.current.run(until: Date().addingTimeInterval(0.2))

    var registeredSources: [TISInputSource] = []
    let candidates = [appBundleID, inputModeID]
    for id in candidates {
        let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource] else {
            continue
        }
        for source in list {
            registeredSources.append(source)
            let enableStatus = TISEnableInputSource(source)
            if enableStatus == noErr {
                print("TISEnableInputSource OK: \(id)")
            } else {
                print("TISEnableInputSource returned OSStatus \(enableStatus) for \(id)")
            }
        }
    }

    guard !registeredSources.isEmpty else {
        throw CLIError.message("Registered bundle but could not find input source \(inputModeID)")
    }

    if selectAfterEnable {
        let filter = [kTISPropertyInputSourceID as String: inputModeID] as CFDictionary
        if let list = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource],
           let mode = list.first
        {
            let selectStatus = TISSelectInputSource(mode)
            if selectStatus == noErr {
                print("TISSelectInputSource OK: \(inputModeID)")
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
            print("[OK] TIS input source registered & enabled in menu bar: \(inputModeID)")
        } else if enabled {
            print("[WARN] TIS input source registered (enabled=\(enabled), activeList=\(!activeList.isEmpty), inHIToolboxPrefs=\(inHIToolboxPrefs)): \(inputModeID)")
        } else {
            print("[WARN] TIS input source registered but disabled: \(inputModeID)")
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

    let pgrep = shellOutput("/usr/bin/pgrep", ["-af", "hx-imed"])
    if pgrep.status == 0 && !pgrep.output.isEmpty {
        print("[WARN] Competing hx-imed process detected: \(pgrep.output)")
    } else {
        print("[OK] No competing hx-imed process running")
    }

    let uid = String(getuid())
    let launchctl = shellOutput("/bin/launchctl", ["print", "gui/\(uid)/org.nix-community.home.hx-imed"])
    if launchctl.status == 0 {
        print("[WARN] LaunchAgent org.nix-community.home.hx-imed is loaded")
    } else {
        print("[OK] LaunchAgent org.nix-community.home.hx-imed is not loaded")
    }

    return hasFailure ? 1 : 0
}

@MainActor
final class SimulatedRexClient: NSView, @MainActor NSTextInputClient {
    let simulatedBundleID = "com.superlogical.rex"
    var ptyEvents: [String] = []
    var remoteLine: String = ""
    var marked: String = ""
    var keyTextAccumulator: [String]?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func receiveUnhandledDelete() {
        ptyEvents.append("BS")
        if !remoteLine.isEmpty {
            remoteLine.removeLast()
        }
    }

    func receiveUnhandledChar(_ text: String) {
        // Matches libghostty: if insertText fired during the same event, raw key text is skipped.
        if let acc = keyTextAccumulator, !acc.isEmpty {
            return
        }
        ptyEvents.append("KEY:\(text)")
        remoteLine.append(text)
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        let str = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        marked = ""
        keyTextAccumulator?.append(str)
        ptyEvents.append("INSERT:\(str)")
        remoteLine.append(str)
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
    }

    func unmarkText() {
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
func runE2EVerify() throws {
    _ = NSApplication.shared
    let provider = KanaKanjiConversionProvider(learningDirectoryURL: nil)
    provider.warmUp()

    // 1. Verify Cocoa NSTextView native replacementRange flow.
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
    print("[OK] Cocoa NSTextView E2E: replacementRange, Space/Shift+Space, auto-commit, Esc cancel")

    // 2. Verify Rex / libghostty terminal PTY FIFO delete + sentinel + auto-commit flow.
    let rexView = SimulatedRexClient(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
    let rexEngine = InputSessionEngine(
        conversionProvider: provider,
        queryClient: { _ in
            ClientQueryContext(
                bundleIdentifier: rexView.simulatedBundleID,
                selectedRangeLocation: nil,
                selectedRangeLength: 0,
                precedingText: nil,
                leftContext: ""
            )
        },
        isAccessibilityTrusted: { true }
    )

    var postedDeleteCount = 0
    func applyRex(_ effects: [EngineEffect]) {
        for effect in effects {
            switch effect {
            case .postTerminalDeletes(let count, _):
                postedDeleteCount = count
            case .setMarkedText(let text, _):
                rexView.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            case .insertText(let text):
                rexView.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            case .replayQueuedEvent(let queued):
                applyRex(rexEngine.handle(queued).effects)
            default:
                break
            }
        }
    }

    func typeRex(_ text: String) {
        for ch in text {
            rexView.keyTextAccumulator = []
            let ev: ImoEvent = ch == " " ? .space(shift: false) : .character(ch, modifiers: [])
            let out = rexEngine.handle(ev)
            applyRex(out.effects)
            if !out.handled {
                rexView.receiveUnhandledChar(String(ch))
            }
            rexView.keyTextAccumulator = nil
        }
    }

    typeRex("git push shiteoite")
    let rexTrigger = rexEngine.handle(.controlJ)
    applyRex(rexTrigger.effects)
    guard postedDeleteCount == 9 else {
        throw CLIError.message("Rex expected 9 posted deletes, got \(postedDeleteCount)")
    }
    guard rexView.marked.isEmpty else {
        throw CLIError.message("Rex marked text must remain empty before sentinel arrives")
    }

    // Deliver FIFO synthetic deletes, interleave a fast physical key, then deliver sentinel.
    for _ in 0..<postedDeleteCount {
        let out = rexEngine.handle(.syntheticDelete(keyUp: false))
        applyRex(out.effects)
        if !out.handled {
            rexView.receiveUnhandledDelete()
        }
        _ = rexEngine.handle(.syntheticDelete(keyUp: true))
    }

    let queuedFastKey = rexEngine.handle(.character("x", modifiers: []))
    guard queuedFastKey.handled else {
        throw CLIError.message("Rex fast key during deletion must be queued")
    }

    let sentinelOut = rexEngine.handle(.syntheticSentinel(keyUp: false))
    applyRex(sentinelOut.effects)
    _ = rexEngine.handle(.syntheticSentinel(keyUp: true))

    guard rexView.remoteLine == "git push しておいてx" else {
        throw CLIError.message("Rex FIFO delete+sentinel+replay failed: expected 'git push しておいてx', got '\(rexView.remoteLine)'")
    }
    guard rexEngine.buffer.text == "x" else {
        throw CLIError.message("Rex buffer after queued key replay failed: expected 'x', got '\(rexEngine.buffer.text)'")
    }

    let firstBS = rexView.ptyEvents.firstIndex(of: "BS") ?? -1
    let firstInsert = rexView.ptyEvents.firstIndex(of: "INSERT:しておいて") ?? -1
    guard firstBS >= 0 && firstInsert > firstBS else {
        throw CLIError.message("Rex PTY ordering violation: events=\(rexView.ptyEvents)")
    }

    // Cancel check on Rex restores original romaji.
    let rexCancelTrigger = rexEngine.handle(.controlJ)
    applyRex(rexCancelTrigger.effects)
    let delCount2 = postedDeleteCount
    for _ in 0..<delCount2 {
        let out = rexEngine.handle(.syntheticDelete(keyUp: false))
        if !out.handled { rexView.receiveUnhandledDelete() }
    }
    let sentinel2 = rexEngine.handle(.syntheticSentinel(keyUp: false))
    applyRex(sentinel2.effects)
    let esc2 = rexEngine.handle(.escape)
    applyRex(esc2.effects)
    guard rexView.remoteLine == "git push しておいてx" else {
        throw CLIError.message("Rex Esc restore failed: got '\(rexView.remoteLine)'")
    }

    print("[OK] Rex/libghostty PTY E2E: FIFO deletes before insertText, queued key replay, auto-commit without drop, Esc restore")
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
