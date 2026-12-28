import Cocoa
import ImoCore
import InputMethodKit
import os

private let logger = Logger(subsystem: "io.github.omihirofumi.inputmethod.Imo", category: "main")

if CommandLine.arguments.contains("--self-check") {
    guard ImoInputController.instancesRespond(to: #selector(ImoInputController.openUserDictionary(_:))) else {
        fputs("ERROR: ImoInputController missing openUserDictionary:\n", stderr)
        exit(1)
    }
    let provider = KanaKanjiConversionProvider()
    let result = provider.convert(romaji: "shiteoite", leftContext: "")
    guard let first = result.candidates.first else {
        fputs("ERROR: empty candidates\n", stderr)
        exit(1)
    }
    let elapsed = String(format: "%.1f", result.elapsedMilliseconds)
    print("OK first=\(first) zenzai=\(result.usedZenzai) bundled_dict=\(provider.usesBundledDictionary) elapsed_ms=\(elapsed) model=\(provider.zenzaiModelURL?.path ?? "none") status=\(provider.zenzStatus)")
    exit(0)
}

if let flagIndex = CommandLine.arguments.firstIndex(of: "--render-dictionary-window") {
    guard flagIndex + 1 < CommandLine.arguments.count else {
        fputs("ERROR: missing output path for --render-dictionary-window\n", stderr)
        exit(1)
    }
    let outputPath = CommandLine.arguments[flagIndex + 1]
    let error = MainActor.assumeIsolated { () -> Error? in
        _ = NSApplication.shared
        let controller = UserDictionaryWindowController()
        do {
            try controller.renderSnapshotPNG(to: URL(fileURLWithPath: outputPath))
            return nil
        } catch {
            return error
        }
    }
    if let error {
        fputs("ERROR: \(error)\n", stderr)
        exit(1)
    }
    print("Rendered user dictionary window snapshot at \(outputPath)")
    exit(0)
}

if let flagIndex = CommandLine.arguments.firstIndex(of: "--render-registration-panel") {
    guard flagIndex + 1 < CommandLine.arguments.count else {
        fputs("ERROR: missing output path for --render-registration-panel\n", stderr)
        exit(1)
    }
    let outputPath = CommandLine.arguments[flagIndex + 1]
    let error = MainActor.assumeIsolated { () -> Error? in
        _ = NSApplication.shared
        let panel = CandidatePanel()
        let state = RegistrationDisplayState(
            targetReading: "おみひろふみ",
            committedWord: "大見",
            subConversion: CandidateDisplayState(
                candidates: ["博史", "博文", "裕史"],
                selectedIndex: 0,
                originalRomaji: "hirofumi"
            ),
            errorMessage: nil
        )
        panel.updateRegistration(
            state: state,
            anchorRect: NSRect(x: 200, y: 400, width: 10, height: 18),
            clientWindowLevel: 0
        )
        do {
            try panel.renderSnapshotPNG(to: URL(fileURLWithPath: outputPath))
            return nil
        } catch {
            return error
        }
    }
    if let error {
        fputs("ERROR: \(error)\n", stderr)
        exit(1)
    }
    print("Rendered SKK registration panel snapshot at \(outputPath)")
    exit(0)
}

guard let bundleID = Bundle.main.bundleIdentifier,
      let connectionName = Bundle.main.infoDictionary?["InputMethodConnectionName"] as? String
else {
    logger.fault("Missing CFBundleIdentifier or InputMethodConnectionName in Info.plist")
    exit(1)
}

// Keep IMKServer strongly retained for the process lifetime so Mach IPC stays alive.
let imkServer = IMKServer(name: connectionName, bundleIdentifier: bundleID)
if imkServer == nil {
    logger.fault("Failed to initialize IMKServer for connection \(connectionName, privacy: .public)")
    exit(1)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
MainActor.assumeIsolated {
    ImoRuntimeEnvironment.shared.installGlobalMouseMonitor()
    ImoRuntimeEnvironment.shared.warmUpAsync()
}
logger.info("Imo started with bundleID=\(bundleID, privacy: .public) connection=\(connectionName, privacy: .public)")
app.run()
