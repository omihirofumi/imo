import Cocoa
import ImoCore
import InputMethodKit
import os

private let logger = Logger(subsystem: "io.github.omihirofumi.inputmethod.Imo", category: "main")

if CommandLine.arguments.contains("--self-check") {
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
