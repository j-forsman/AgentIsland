import AppKit
import Foundation

struct LocalServerScanner {
    func scan() -> [LocalServer] {
        let output = run("/usr/sbin/lsof", arguments: ["-nP", "-iTCP", "-sTCP:LISTEN"])
        let lines = output.split(separator: "\n").map(String.init)
        guard lines.count > 1 else { return [] }

        var servers: [LocalServer] = []
        for line in lines.dropFirst() {
            let columns = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard columns.count >= 9,
                  let pid = Int32(columns[1]),
                  let port = parsePort(from: columns.last ?? ""),
                  (3000...9999).contains(port),
                  let url = URL(string: "http://localhost:\(port)") else {
                continue
            }
            servers.append(LocalServer(
                port: port,
                url: url,
                processName: columns[0],
                pid: pid,
                projectPath: cwd(for: pid)
            ))
        }

        return Array(Set(servers)).sorted { lhs, rhs in
            if lhs.port == rhs.port {
                return lhs.pid < rhs.pid
            }
            return lhs.port < rhs.port
        }
    }

    private func parsePort(from endpoint: String) -> Int? {
        let cleaned = endpoint.replacingOccurrences(of: ")", with: "")
        guard let portString = cleaned.split(separator: ":").last else {
            return nil
        }
        return Int(portString)
    }

    private func cwd(for pid: Int32) -> String? {
        let output = run("/usr/sbin/lsof", arguments: ["-a", "-p", "\(pid)", "-d", "cwd", "-Fn"])
        return output
            .split(separator: "\n")
            .map(String.init)
            .first(where: { $0.hasPrefix("n/") })
            .map { String($0.dropFirst()) }
    }

    private func run(_ launchPath: String, arguments: [String]) -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = Pipe()

        do {
            try process.run()
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8) ?? ""
        } catch {
            debugPrint("AgentIsland: command failed \(launchPath) \(arguments): \(error)")
            return ""
        }
    }
}
