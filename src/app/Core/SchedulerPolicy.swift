import Foundation

/// What the daily check should be, and which problem strip to show (rotation-app 6, 15). Pure functions.
enum SchedulerPolicy {
    /// True when launchd already matches the settings: registered at the check time with this app's script while
    /// some profile rotates automatically, otherwise not registered.
    static func inSync(_ state: LaunchdState, anyAuto: Bool, checkTime: String) -> Bool {
        anyAuto ? state.loaded && !state.mismatch && state.time == checkTime : !state.loaded
    }

    /// One strip, in the order register, moved, missing, failed (rotation-app 15.6).
    static func alert(_ state: LaunchdState, anyAuto: Bool, checkTime: String, error: String?) -> SchedulerAlert? {
        if let error { return .register(error) }
        if state.mismatch { return .moved }
        if anyAuto && (!state.loaded || state.time != checkTime) { return .missing }
        if state.loaded, let exit = state.lastExit, exit != "0", exit != "(never exited)" { return .failed(exit) }
        return nil
    }

    /// "HH:MM" -> (hour, minute); anything else is the default 10:30.
    static func hourMinute(_ checkTime: String) -> (Int, Int) {
        let parts = checkTime.split(separator: ":").compactMap { Int($0) }
        return parts.count == 2 ? (parts[0], parts[1]) : (10, 30)
    }

    /// `launchctl print` output and the installed plist -> state.
    static func parse(printCode: Int32, printOutput: String, plist: Data?) -> LaunchdState {
        guard printCode == 0 else { return LaunchdState() }
        var st = LaunchdState(loaded: true)
        if let plist,
           let dict = try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
           let args = dict["ProgramArguments"] as? [String], args.count > 1 {
            st.script = args[1]
            let at = dict["StartCalendarInterval"] as? [String: Any]
            st.hour = at?["Hour"] as? Int
            st.minute = at?["Minute"] as? Int
        }
        for raw in printOutput.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("runs = ") { st.runs = Int(line.dropFirst(7)) }
            if line.hasPrefix("last exit code = ") { st.lastExit = String(line.dropFirst(17)) }
        }
        return st
    }
}
