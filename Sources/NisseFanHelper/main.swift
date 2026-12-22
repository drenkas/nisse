import Foundation
import NisseCore

// Privileged CLI helper for applying AppleSMC fan control modes (`auto`, `cool`, `max`).
let arguments = Array(CommandLine.arguments.dropFirst())

guard arguments.count == 1, let mode = FanMode(rawValue: arguments[0]) else {
    let usage = "Usage: nisse-fan-helper <auto|cool|max>\n"
    FileHandle.standardError.write(Data(usage.utf8))
    exit(EXIT_FAILURE)
}

let client = SMCClient()

do {
    try client.setFanMode(mode)
    let output = "Applied fan mode '\(mode.rawValue)' successfully.\n"
    FileHandle.standardOutput.write(Data(output.utf8))
    exit(EXIT_SUCCESS)
} catch {
    let message = "Error applying fan mode '\(mode.rawValue)': \(error.localizedDescription)\n"
    FileHandle.standardError.write(Data(message.utf8))
    exit(EXIT_FAILURE)
}
