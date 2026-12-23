import AppKit
import Foundation

struct LocalServerScanner {
    /// lsof normally answers well within a second; anything slower is killed so a
    /// stuck subprocess can't hold the RefreshEngine actor (and with it every
    /// later refresh) forever.
    private static let commandTimeout: TimeInterval = 10

    func scan() -> [LocalServer] {
        let output = run("/usr/sbin/lsof", arguments: ["-nP", "-iTCP", "-sTCP:LISTEN"])
        let lines = output.split(separator: "\n").map(String.init)
        guard lines.count > 1 else { return [] }

        var servers: [LocalServer] = []
        // One cwd lookup per process, not per listening socket.
        var cwdByPID: [Int32: String?] = [:]
        for line in lines.dropFirst() {
            guard let entry = Self.parseListenLine(line),
                  (3000...9999).contains(entry.port),
                  let url = URL(string: "http://localhost:\(entry.port)") else {
                continue
            }
            let projectPath: String?
            if let cached = cwdByPID[entry.pid] {
                projectPath = cached
            } else {
                projectPath = cwd(for: entry.pid)
                cwdByPID[entry.pid] = projectPath
            }
            servers.append(LocalServer(
                port: entry.port,
                url: url,
                processName: entry.command,
                pid: entry.pid,
                projectPath: projectPath
            ))
        }

        return Array(Set(servers)).sorted { lhs, rhs in
            if lhs.port == rhs.port {
                return lhs.pid < rhs.pid
            }
            return lhs.port < rhs.port
        }
    }

    /// One row of `lsof -nP -iTCP -sTCP:LISTEN`:
    /// `COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME`, where NAME is e.g.
    /// `*:3000 (LISTEN)` or `[::1]:5173 (LISTEN)`. The `(LISTEN)` state is its own
    /// whitespace-separated token, so the port lives in the last token that
    /// contains a colon, not in the last token.
    static func parseListenLine(_ line: String) -> (command: String, pid: Int32, port: Int)? {
        let columns = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard columns.count >= 9,
              let pid = Int32(columns[1]),
              let name = columns.last(where: { $0.contains(":") }),
              let portText = name.split(separator: ":").last,
              let port = Int(portText) else {
            return nil
        }
        return (columns[0], pid, port)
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
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            debugPrint("AgentIsland: command failed \(launchPath) \(arguments): \(error)")
            return ""
        }

        // Killing a hung child closes its end of the pipe, which ends the read below.
        let child = ProcessBox(process)
        let deadline = DispatchWorkItem {
            if child.process.isRunning { child.process.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.commandTimeout, execute: deadline)

        // Drain stdout *before* waiting: the child blocks in write() once the
        // pipe buffer is full, so waiting first deadlocks on large output (many
        // listening sockets) and froze every later refresh.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        deadline.cancel()
        // Lossy decode: one invalid byte (e.g. a truncated multibyte COMMAND
        // name) must not discard the whole listing.
        return String(decoding: data, as: UTF8.self)
    }
}

/// Lets the timeout closure reference the Process; it only calls the
/// thread-safe isRunning/terminate.
private final class ProcessBox: @unchecked Sendable {
    let process: Process
    init(_ process: Process) { self.process = process }
}
