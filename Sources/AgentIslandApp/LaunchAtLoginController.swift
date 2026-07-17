import Darwin
import Foundation

enum LaunchAtLoginController {
    private static let label = "io.github.j-forsman.AgentIsland"

    private static var agentsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("LaunchAgents", isDirectory: true)
    }

    private static var plistURL: URL {
        agentsDirectory.appendingPathComponent("\(label).plist")
    }

    static var isEnabled: Bool {
        guard
            let data = try? Data(contentsOf: plistURL),
            let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
            let dictionary = plist as? [String: Any],
            dictionary["Label"] as? String == label,
            let arguments = dictionary["ProgramArguments"] as? [String],
            arguments.first == executablePath
        else {
            return false
        }
        return true
    }

    static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try install()
        } else {
            try uninstall()
        }
    }

    private static var executablePath: String? {
        Bundle.main.executableURL?.path
    }

    private static func install() throws {
        guard let executablePath else {
            throw LaunchAtLoginError.missingExecutable
        }

        try FileManager.default.createDirectory(at: agentsDirectory, withIntermediateDirectories: true)

        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executablePath],
            "RunAtLoad": true
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: plistURL, options: .atomic)

        _ = try? runLaunchctl(["bootout", domain, plistURL.path])
        try runLaunchctl(["bootstrap", domain, plistURL.path])
        try runLaunchctl(["enable", "\(domain)/\(label)"])
    }

    private static func uninstall() throws {
        _ = try? runLaunchctl(["bootout", domain, plistURL.path])
        if FileManager.default.fileExists(atPath: plistURL.path) {
            try FileManager.default.removeItem(at: plistURL)
        }
    }

    private static var domain: String {
        "gui/\(getuid())"
    }

    @discardableResult
    private static func runLaunchctl(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments

        let output = Pipe()
        let error = Pipe()
        process.standardOutput = output
        process.standardError = error

        try process.run()
        process.waitUntilExit()

        let outputText = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let errorText = String(data: error.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""

        guard process.terminationStatus == 0 else {
            throw LaunchAtLoginError.launchctl(errorText.isEmpty ? outputText : errorText)
        }
        return outputText
    }
}

enum LaunchAtLoginError: LocalizedError {
    case missingExecutable
    case launchctl(String)

    var errorDescription: String? {
        switch self {
        case .missingExecutable:
            "Could not find the AgentIsland executable."
        case .launchctl(let message):
            message.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}
