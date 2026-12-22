import Foundation
import NisseCore

// Minimal CLI stub for privileged SMC fan control (`auto`, `cool`, `max`).
let arguments = CommandLine.arguments.dropFirst()

guard let rawMode = arguments.first, let mode = FanMode(rawValue: rawMode), arguments.count == 1 else {
    let usage = "Usage: nisse-fan-helper <auto|cool|max>\n"
    FileHandle.standardError.write(Data(usage.utf8))
    exit(EXIT_FAILURE)
}

print("nisse-fan-helper stub: requested mode '\(mode.rawValue)'")
exit(EXIT_SUCCESS)
