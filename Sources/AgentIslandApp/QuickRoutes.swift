import Foundation

enum QuickRoutes {
    static func routes(settings: AgentIslandSettings) -> [QuickRoute] {
        var routes: [QuickRoute] = []
        if settings.codexEnabled {
            routes.append(contentsOf: [
                route(.codex, "Skills", "\(settings.codexRoot)/skills"),
                route(.codex, "Plugins", "\(settings.codexRoot)/plugins"),
                route(.codex, "Config", "\(settings.codexRoot)/config.toml"),
                route(.codex, "Logs", "\(settings.codexRoot)/sessions"),
                route(.codex, "Root", settings.codexRoot)
            ])
        }
        if settings.claudeEnabled {
            routes.append(contentsOf: [
                route(.claude, "Skills", "\(settings.claudeRoot)/skills"),
                route(.claude, "Plugins", "\(settings.claudeRoot)/plugins"),
                route(.claude, "Config", "\(settings.claudeRoot)/settings.json"),
                route(.claude, "Logs", "\(settings.claudeRoot)/projects"),
                route(.claude, "Root", settings.claudeRoot)
            ])
        }
        return routes
    }

    private static func route(_ agent: AgentKind, _ label: String, _ path: String) -> QuickRoute {
        QuickRoute(
            agent: agent,
            label: label,
            path: path,
            exists: FileManager.default.fileExists(atPath: path)
        )
    }
}
