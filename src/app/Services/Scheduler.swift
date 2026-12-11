import Foundation

/// The daily check in launchd (rotation-app 6). The model decides with SchedulerPolicy and asks this to act.
protocol Scheduling {
    func state() async -> LaunchdState
    /// Register at hour:minute with this app's script (replacing a registered job), or unregister.
    /// Returns an error text, or nil.
    func apply(register: Bool, hour: Int, minute: Int, wasLoaded: Bool) async -> String?
    /// Remove a job left under the label of 1.5.1 and earlier, so the check never runs twice.
    func removeLegacyJob() async
}

struct LaunchdScheduler: Scheduling {
    private var domain: String { "gui/\(getuid())" }

    private func launchctl(_ args: [String]) async -> (Int32, String) {
        await Shell.run("/bin/launchctl", args)
    }

    func state() async -> LaunchdState {
        let (code, out) = await launchctl(["print", "\(domain)/\(Config.label)"])
        return SchedulerPolicy.parse(printCode: code, printOutput: out,
                                     plist: FileManager.default.contents(atPath: Config.launchAgent))
    }

    func apply(register: Bool, hour: Int, minute: Int, wasLoaded: Bool) async -> String? {
        var r: (Int32, String) = (0, "")
        if wasLoaded {
            r = await launchctl(["bootout", "\(domain)/\(Config.label)"])
            if register { r = (0, "") }  // registering again below decides
        }
        if register {
            r = writePlist(hour: hour, minute: minute)
            if r.0 == 0 { r = await launchctl(["bootstrap", domain, Config.launchAgent]) }
        }
        return r.0 == 0 ? nil : String(r.1.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
    }

    func removeLegacyJob() async {
        if (await launchctl(["print", "\(domain)/\(Config.legacyLabel)"])).0 == 0 {
            _ = await launchctl(["bootout", "\(domain)/\(Config.legacyLabel)"])
        }
        try? FileManager.default.removeItem(atPath: Config.legacyLaunchAgent)
    }

    private func writePlist(hour: Int, minute: Int) -> (Int32, String) {
        do {
            try FileManager.default.createDirectory(atPath: (Config.launchAgent as NSString).deletingLastPathComponent,
                                                    withIntermediateDirectories: true)
            try Config.launchAgentPlist(hour: hour, minute: minute).write(to: URL(fileURLWithPath: Config.launchAgent),
                                                                          options: .atomic)
            return (0, "")
        } catch {
            return (-1, error.localizedDescription)
        }
    }
}
