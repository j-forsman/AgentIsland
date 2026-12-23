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

    /// True whenever a login item with this label exists, even one left behind
    /// by another build or launch mode, so Settings never shows "off" while
    /// something still runs at login. Turning the toggle off removes it.
    static var isEnabled: Bool {
        registeredPlist != nil
    }

    /// The executable the login item launches, for display in Settings.
    static var registeredExecutablePath: String? {
        (registeredPlist?["ProgramArguments"] as? [String])?.first
    }

    /// False when the registered login item runs something outside an
    /// installed app bundle, e.g. one left from before this check existed.
    static var registeredItemIsInstalled: Bool {
        guard let executable = registeredExecutablePath else { return true }
        let bundle = URL(fileURLWithPath: executable)
            .deletingLastPathComponent()   // MacOS
            .deletingLastPathComponent()   // Contents
            .deletingLastPathComponent()   // AgentIsland.app
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
        return isInstalledLocation(bundlePath: bundle.path, home: home)
    }

    private static var registeredPlist: [String: Any]? {
        guard
            let data = try? Data(contentsOf: plistURL),
            let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
            let dictionary = plist as? [String: Any],
            dictionary["Label"] as? String == label
        else {
            return nil
        }
        return dictionary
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

    /// Only an app bundle installed in /Applications or ~/Applications may be
    /// registered. A build inside a checkout (`.build`, DerivedData) is
    /// rewritten by every build and writable by anything working in that
    /// checkout, and launchd would run whatever is there at each login.
    static func isInstalledLocation(bundlePath: String, home: String) -> Bool {
        let path = URL(fileURLWithPath: bundlePath).resolvingSymlinksInPath().path
        guard path.hasSuffix(".app") else { return false }
        return path.hasPrefix("/Applications/") || path.hasPrefix(home + "/Applications/")
    }

    private static func install() throws {
        guard let executablePath else {
            throw LaunchAtLoginError.missingExecutable
        }
        let bundlePath = Bundle.main.bundleURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
        guard isInstalledLocation(bundlePath: bundlePath, home: home) else {
            throw LaunchAtLoginError.notInstalled(bundlePath)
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

        // One pipe for both streams, drained before waiting: waiting first
        // deadlocks once output exceeds the pipe buffer.
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output

        try process.run()
        let outputText = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            throw LaunchAtLoginError.launchctl(outputText)
        }
        return outputText
    }
}

enum LaunchAtLoginError: LocalizedError {
    case missingExecutable
    case notInstalled(String)
    case launchctl(String)

    var errorDescription: String? {
        switch self {
        case .missingExecutable:
            "Could not find the AgentIsland executable."
        case .notInstalled(let path):
            "Start with macOS only works for an installed copy, not \(path). Run ./run-signed.sh --install and turn this on from the copy in ~/Applications."
        case .launchctl(let message):
            message.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}
