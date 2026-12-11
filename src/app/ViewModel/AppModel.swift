import AppKit
import SwiftUI

@MainActor
final class Model: ObservableObject {
    @Published var profiles: [ProfileStatus] = []
    @Published var selected: String?
    @Published var loaded = false
    @Published var loading = false
    @Published var loadError: String?
    @Published var launchd = LaunchdState()
    @Published var readiness: Readiness?
    @Published var logLines: [String] = []
    @Published var rotatingProfile: String?
    @Published var stepsProfile: String?
    @Published var steps: [RotationStep] = []
    @Published var result: RotationResult?
    @Published var message: String?
    @Published var sheet: FormSheet?
    @Published var checkTime = Config.defaultCheckTime
    @Published var tab: DetailTab = ProcessInfo.processInfo.environment["AKR_TAB"] == "log" ? .log : .rotate {
        didSet { if tab == .log { logAlert = false } }
    }
    @Published var logAlert = false          // a rotation failed and the log tab was not opened yet
    @Published var schedulerError: String?
    @Published var confirmRotate: String?    // profile whose rotation waits for the confirmation dialog
    @Published var lastRotations: [String: LastRotation] = [:]
    private var rotationStart = Date()
    private var newKey: String?, oldKey: String?, tagNote: String?

    var ready: Bool { readiness?.ready ?? true }
    var busy: Bool { rotatingProfile != nil }
    /// Profile actions of the menus (rotation-app 14.4).
    func canRotate(_ p: ProfileStatus) -> Bool { ready && !busy && p.problem == nil && p.age_days != nil }
    var canChange: Bool { ready && !busy }

    /// Shown strip, in the order of rotation-app 15.6. AKR_FAKE_ALERT forces one for screen checks ("none" hides).
    var alert: SchedulerAlert? {
        if let fake = ProcessInfo.processInfo.environment["AKR_FAKE_ALERT"] {
            switch fake {
            case "register": return .register("Bootstrap failed: 5: Input/output error")
            case "moved": return .moved
            case "missing": return .missing
            case "failed": return .failed("1")
            default: return nil
            }
        }
        if preview || !ready { return nil }
        if let e = schedulerError { return .register(e) }
        if launchd.mismatch { return .moved }
        if profiles.contains(where: \.auto) && (!launchd.loaded || launchd.time != checkTime) { return .missing }
        if launchd.loaded, let exit = launchd.lastExit, exit != "0", exit != "(never exited)" { return .failed(exit) }
        return nil
    }

    var current: ProfileStatus? { profiles.first { $0.profile == selected } }
    /// Preview (screen check): AKR_FAKE_LIST=<json> is read instead of the script, and nothing is changed.
    let fakeList = ProcessInfo.processInfo.environment["AKR_FAKE_LIST"]
    var preview: Bool { fakeList != nil }
    private func blockedInPreview() -> Bool {
        if preview { message = "미리보기에서는 바꾸지 않습니다" }
        return preview
    }

    func refresh() async {
        loading = true
        defer { loading = false }
        if !preview {
            let r = await Readiness.check()
            readiness = r
            if !r.ready {  // nothing to list until the tools are there (9.2)
                profiles = []
                loaded = true
                launchd = Self.parseLaunchd(await Shell.run("/bin/launchctl", ["print", "gui/\(getuid())/\(Config.label)"]))
                return
            }
        }
        let list: (String, [String]) = fakeList.map { ("/bin/cat", [$0]) }
            ?? (Config.python, [Config.scriptPath, "--list", "--json"])
        async let s = Shell.run(list.0, list.1)
        async let l = Shell.run("/bin/launchctl", ["print", "gui/\(getuid())/\(Config.label)"])
        let (code, out) = await s
        if let list = Shell.lastJSON(ListResponse.self, out) {
            profiles = list.profiles
            checkTime = list.check_time ?? Config.defaultCheckTime
            loadError = nil
            if selected == nil || !profiles.contains(where: { $0.profile == selected }) {
                let wanted = ProcessInfo.processInfo.environment["AKR_SELECT"]  // screen check: profile to show first
                selected = (profiles.first { $0.profile == wanted } ?? profiles.first { $0.problem == nil } ?? profiles.first)?.profile
            }
        } else {
            loadError = "프로파일 목록을 읽지 못했습니다(종료 코드 \(code)). \(out.prefix(300))"
        }
        loaded = true
        launchd = Self.parseLaunchd(await l)
        loadLog()
        if let open = ProcessInfo.processInfo.environment["AKR_OPEN_SHEET"], sheet == nil, !openedSheet {
            openedSheet = true  // screen check: show a form once (rotation-app 8.5)
            sheet = open == "add" ? .add : selected.map { open == "delete" ? .delete($0) : .edit($0) }
        }
    }
    private var openedSheet = false

    static func parseLaunchd(_ r: (Int32, String)) -> LaunchdState {
        guard r.0 == 0 else { return LaunchdState() }
        var st = LaunchdState(loaded: true)
        if let data = FileManager.default.contents(atPath: Config.launchAgent),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let args = plist["ProgramArguments"] as? [String], args.count > 1 {
            st.script = args[1]
            let at = plist["StartCalendarInterval"] as? [String: Any]
            st.hour = at?["Hour"] as? Int
            st.minute = at?["Minute"] as? Int
        }
        for raw in r.1.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("runs = ") { st.runs = Int(line.dropFirst(7)) }
            if line.hasPrefix("last exit code = ") { st.lastExit = String(line.dropFirst(17)) }
        }
        return st
    }

    func loadLog() {
        let text = (try? String(contentsOfFile: Config.logPath, encoding: .utf8)) ?? ""
        let all = text.split(separator: "\n").map(String.init)
        logLines = Array(all.suffix(400))
        lastRotations = Self.lastRotations(all)
    }

    /// For each profile: the last "교체 완료" line and the seconds from the "현재 키" line before it.
    nonisolated static func lastRotations(_ lines: [String]) -> [String: LastRotation] {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var start: [String: Date] = [:], out: [String: LastRotation] = [:]
        for line in lines where line.count > 22 {
            let rest = line.dropFirst(20)
            guard rest.hasPrefix("["), let close = rest.firstIndex(of: "]") else { continue }
            let profile = String(rest[rest.index(after: rest.startIndex)..<close])
            let time = f.date(from: String(line.prefix(19)))
            if rest.contains("] 현재 키 ") { start[profile] = time }
            if rest.contains("교체 완료") {
                var secs: Int?
                if let time, let begun = start[profile] { secs = Int(time.timeIntervalSince(begun).rounded()) }
                out[profile] = LastRotation(at: String(line.prefix(16)), seconds: secs)
            }
        }
        return out
    }

    /// Change one profile's auto rotation or period through the script (settings file).
    /// Register a new key profile (key-rotation 9, rotation-app 11). The key goes to the script's stdin only.
    /// Returns an error message, or nil when registered. A requested first rotation runs like [지금 교체].
    func addProfile(name: String, keyId: String, secret: String, region: String?, output: String?, period: Int,
                    auto: Bool, rotateNow: Bool) async -> String? {
        if preview { return "미리보기에서는 바꾸지 않습니다" }
        var args = [Config.scriptPath, "--profile", name, "--add", "--period", String(period), "--auto", auto ? "on" : "off"]
        if let region { args += ["--region", region] }
        if let output { args += ["--output", output] }
        let input = try? JSONSerialization.data(withJSONObject: ["aws_access_key_id": keyId, "aws_secret_access_key": secret])
        let (code, out) = await Shell.run(Config.python, args, input: input)
        guard code == 0, let r = Shell.lastJSON(AddResponse.self, out) else { return ProfileForm.failure(out) }
        selected = r.profile
        await refresh()
        if rotateNow { rotate(r.profile) }
        return nil
    }

    /// Rename / default region / output format (key-rotation 10, rotation-app 12). Values nil = unchanged, "" = remove.
    func editProfile(_ profile: String, rename: String?, region: String?, output: String?) async -> String? {
        if preview { return "미리보기에서는 바꾸지 않습니다" }
        var args = [Config.scriptPath, "--profile", profile, "--edit"]
        if let rename { args += ["--rename", rename] }
        if let region { args += ["--region", region.isEmpty ? "none" : region] }
        if let output { args += ["--output", output.isEmpty ? "none" : output] }
        let (code, out) = await Shell.run(Config.python, args)
        guard code == 0, let r = Shell.lastJSON(EditResponse.self, out) else { return ProfileForm.failure(out) }
        selected = r.profile
        await refresh()
        return nil
    }

    /// Delete a profile from this Mac, and its IAM key when asked (key-rotation 11, rotation-app 13).
    func deleteProfile(_ profile: String, deleteKey: Bool) async -> String? {
        if preview { return "미리보기에서는 바꾸지 않습니다" }
        var args = [Config.scriptPath, "--profile", profile, "--delete"]
        if deleteKey { args.append("--delete-key") }
        let (code, out) = await Shell.run(Config.python, args)
        guard code == 0, Shell.lastJSON(DeleteResponse.self, out) != nil else { return ProfileForm.failure(out) }
        if stepsProfile == profile { stepsProfile = nil; steps = []; result = nil }
        selected = nil  // refresh picks the first profile
        await refresh()
        return nil
    }

    func configure(_ profile: String, auto: Bool? = nil, period: Int? = nil) async {
        if blockedInPreview() { return }
        var args = [Config.scriptPath, "--profile", profile, "--configure"]
        if let auto { args += ["--auto", auto ? "on" : "off"] }
        if let period { args += ["--period", String(period)] }
        let (code, out) = await Shell.run(Config.python, args)
        if code == 0, let r = Shell.lastJSON(ConfigureResponse.self, out),
           let i = profiles.firstIndex(where: { $0.profile == r.profile }) {
            profiles[i].auto = r.auto
            profiles[i].period_days = r.period_days
            message = nil
            if auto != nil { await syncScheduler() }  // rotation-app 3.2
        } else {
            message = "\(profile) 설정을 바꾸지 못했습니다: \(out.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))"
        }
        loadLog()
    }

    /// The daily check time for all profiles (key-rotation 12, rotation-app 3.7).
    func setCheckTime(_ value: String) async {
        if blockedInPreview() { return }
        let (code, out) = await Shell.run(Config.python, [Config.scriptPath, "--check-time", value])
        if code == 0, let r = Shell.lastJSON(CheckTimeResponse.self, out) {
            checkTime = r.check_time
            message = nil
            await syncScheduler()
        } else {
            message = "확인 시간을 바꾸지 못했습니다: \(out.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))"
        }
        loadLog()
    }

    /// Keep the daily check as the settings want it (rotation-app 6): registered at the check time with this app's
    /// script while some profile rotates automatically, else not registered. Changes launchd only when it differs.
    func syncScheduler() async {
        if preview || !ready { return }
        let domain = "gui/\(getuid())"
        // A job left by 1.5.1 or earlier under the old label: remove it before registering the new one
        if (await Shell.run("/bin/launchctl", ["print", "\(domain)/\(Config.legacyLabel)"])).0 == 0 {
            _ = await Shell.run("/bin/launchctl", ["bootout", "\(domain)/\(Config.legacyLabel)"])
        }
        try? FileManager.default.removeItem(atPath: Config.legacyLaunchAgent)
        let parts = checkTime.split(separator: ":").compactMap { Int($0) }
        let (hour, minute) = parts.count == 2 ? (parts[0], parts[1]) : (10, 30)
        let want = profiles.contains(where: \.auto)
        let current = launchd
        let fine = want ? current.loaded && !current.mismatch && current.time == checkTime : !current.loaded
        if fine { schedulerError = nil; return }
        var r: (Int32, String) = (0, "")
        if current.loaded {
            r = await Shell.run("/bin/launchctl", ["bootout", "\(domain)/\(Config.label)"])
            if want { r = (0, "") }  // registering again below decides
        }
        if want {
            r = writeLaunchAgent(hour: hour, minute: minute)
            if r.0 == 0 { r = await Shell.run("/bin/launchctl", ["bootstrap", domain, Config.launchAgent]) }
        }
        schedulerError = r.0 == 0 ? nil : String(r.1.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        launchd = Self.parseLaunchd(await Shell.run("/bin/launchctl", ["print", "\(domain)/\(Config.label)"]))
    }

    private func writeLaunchAgent(hour: Int, minute: Int) -> (Int32, String) {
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

    func copyName(_ profile: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(profile, forType: .string)
    }

    func installCommandLineTools() {
        Task { _ = await Shell.run("/usr/bin/xcode-select", ["--install"]) }
    }

    // Rotate one profile now: run the script with --profile P --force and follow its log lines.
    func rotate(_ profile: String) {
        if blockedInPreview() { return }
        rotatingProfile = profile
        stepsProfile = profile
        result = nil
        newKey = nil; oldKey = nil; tagNote = nil
        logAlert = false
        tab = .rotate  // rotation-app 7.5
        rotationStart = Date()
        steps = RotationStep.template
        steps[0].state = .running
        // Streaming delivers every line on the main queue before the exit code, so finish() sees the last line.
        do {
            try Streaming.run(Config.python, [Config.scriptPath, "--profile", profile, "--force"],
                              onLine: { line in MainActor.assumeIsolated { self.handle(line) } },
                              onExit: { code in MainActor.assumeIsolated { self.finish(code) } })
        } catch {
            finish(-1)
            message = "스크립트를 실행하지 못했습니다: \(error.localizedDescription)"
        }
    }

    private func handle(_ line: String) {
        logLines.append(line)
        if line.contains("실패") || line.contains("중단") || line.contains("오류") {
            if let i = steps.firstIndex(where: { $0.state == .running }) { steps[i].state = .failed }
            steps[4].state = .failed
            result = .failure(Self.stripTime(line), stopped: line.contains("중단"))
            return
        }
        // Parts of the success line (rotation-app 5.4)
        if let m = line.range(of: #"새 키 (\S+) 만듦"#, options: .regularExpression) {
            newKey = String(line[m].dropFirst(4).dropLast(3))
        }
        if let m = line.range(of: #"옛 키 (\S+) 비활성화"#, options: .regularExpression) {
            oldKey = String(line[m].dropFirst(4).dropLast(5))
        }
        if line.contains("태그 붙임:") { tagNote = "태그 붙임" }
        if line.contains("경고: 태그") { tagNote = "태그 경고" }
        let now = Int(Date().timeIntervalSince(rotationStart).rounded())
        for i in 0..<4 where steps[i].state != .done && line.contains(steps[i].marker) {
            for j in 0...i where steps[j].state != .done { steps[j].state = .done; steps[j].seconds = now }
            if i < 3 { steps[i + 1].state = .running }
        }
    }

    private func finish(_ code: Int32) {
        rotatingProfile = nil
        if code == 0, steps[3].state == .done, result == nil {
            steps[4].state = .done
            steps[4].seconds = Int(Date().timeIntervalSince(rotationStart).rounded())
            var text = "교체 완료 · 새 키 \(newKey ?? "-") · 옛 키 \(oldKey ?? "-") 삭제"
            if let tagNote { text += " · \(tagNote)" }
            result = .success(text)
        } else {
            if result == nil {
                result = .failure("교체가 끝나지 않았습니다(종료 코드 \(code)). 기록을 확인하세요.", stopped: false)
            }
            if let i = steps.firstIndex(where: { $0.state == .running }) { steps[i].state = .failed }
            steps[4].state = .failed
            if tab != .log { logAlert = true }
        }
        Task { await refresh() }
    }

    nonisolated static func stripTime(_ line: String) -> String {
        line.count > 20 ? String(line.dropFirst(20)) : line  // "YYYY-MM-DD HH:MM:SS "
    }
}
