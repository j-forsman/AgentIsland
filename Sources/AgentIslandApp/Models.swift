import Foundation
import SwiftUI

enum AgentKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case codex
    case claude

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude"
        }
    }

    var symbolName: String {
        switch self {
        case .codex: "terminal"
        case .claude: "brain.head.profile"
        }
    }

    var tint: Color {
        switch self {
        case .codex: .cyan
        case .claude: .orange
        }
    }
}

enum InferredState: String, Codable, CaseIterable, Sendable {
    case attention
    case active
    case idle
    case stale

    var displayName: String {
        switch self {
        case .attention: "Needs attention"
        case .active: "Active"
        case .idle: "Idle"
        case .stale: "Stale"
        }
    }

    var symbolName: String {
        switch self {
        case .attention: "exclamationmark.circle.fill"
        case .active: "dot.radiowaves.left.and.right"
        case .idle: "moon"
        case .stale: "archivebox"
        }
    }

    var tint: Color {
        switch self {
        case .attention: .yellow
        case .active: .green
        case .idle: .secondary
        case .stale: .gray
        }
    }
}

struct SessionSummary: Identifiable, Hashable, Sendable {
    let id: String
    let agent: AgentKind
    let projectName: String
    let sourcePath: String
    let lastUpdated: Date
    var inferredState: InferredState
    let lastActivityText: String
    let modelName: String?
    let contextWindow: Int?
    let tokenCount: Int?
    let eventCounts: [String: Int]
    let events: [ActivityEvent]
    /// The session's working directory (cwd), when the JSONL records one.
    var projectPath: String? = nil
}

struct ActivityEvent: Identifiable, Hashable, Sendable {
    let id = UUID()
    let timestamp: Date?
    let kind: String
    let title: String
    let detail: String?
    let sourceLine: Int
}

struct LocalServer: Identifiable, Hashable, Sendable {
    var id: String { "\(pid)-\(port)" }
    let port: Int
    let url: URL
    let processName: String
    let pid: Int32
    let projectPath: String?
}

struct QuickRoute: Identifiable, Hashable, Sendable {
    var id: String { "\(agent.rawValue)-\(label)" }
    let agent: AgentKind
    let label: String
    let path: String
    let exists: Bool
}

struct UsageSnapshot: Identifiable, Hashable, Sendable {
    var id: AgentKind { agent }
    let agent: AgentKind
    let title: String
    let usedTokens: Int?
    let limitTokens: Int?
    let secondaryUsedTokens: Int?
    let secondaryLabel: String?
    let resetText: String?
    var secondaryResetText: String? = nil
    let sourceText: String
    let updatedAt: Date?

    var progress: Double? {
        guard let usedTokens, let limitTokens, limitTokens > 0 else {
            return nil
        }
        return min(1, Double(usedTokens) / Double(limitTokens))
    }
}

struct AgentIslandSettings: Equatable, Sendable {
    var codexEnabled = true
    var claudeEnabled = true
    var serversEnabled = true
    var quotaWarningsEnabled = true
    var launchAtLoginEnabled = false
    var codexRoot: String = NSString(string: "~/.codex").expandingTildeInPath
    var claudeRoot: String = NSString(string: "~/.claude").expandingTildeInPath
    /// Written by claude-statusline.sh (see README); not user-editable.
    var claudeStatusLineFile: String = NSString(string: "~/.agentisland/claude-rate-limits.json").expandingTildeInPath
    /// Opt-in: fetch Claude usage with Claude Code's login token (ClaudeUsageClient).
    var claudeLiveUsageEnabled = false
    var codexLiveUsageEnabled = false
}
