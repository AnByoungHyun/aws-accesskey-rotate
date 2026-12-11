import AppKit
import SwiftUI

/// The state the views show and every action they start (MVVM). Work outside the app goes through the injected
/// services (script, launchd); decisions that need no I/O are in Core (RotationTracker, LogParser, SchedulerPolicy).
@MainActor
final class AppModel: ObservableObject {
    @Published var profiles: [ProfileStatus] = []
    @Published var selected: String?
    @Published var loaded = false
    @Published var loading = false
    @Published var loadError: String?
    @Published var launchd = LaunchdState()
    @Published var readiness: Readiness?
    @Published var logLines: [String] = []
    @Published var lastRotations: [String: LastRotation] = [:]
    @Published var rotatingProfile: String?
    @Published var stepsProfile: String?     // the profile whose steps and result are shown
    @Published private(set) var tracker = RotationTracker()
    @Published var message: String?
    @Published var sheet: FormSheet?
    @Published var checkTime = Config.defaultCheckTime
    @Published var tab: DetailTab = ProcessInfo.processInfo.environment["AKR_TAB"] == "log" ? .log : .rotate {
        didSet { if tab == .log { logAlert = false } }
    }
    @Published var logAlert = false          // a rotation failed and the log tab was not opened yet
    @Published var schedulerError: String?
    @Published var confirmRotate: String?    // profile whose rotation waits for the confirmation dialog

    private let script: RotationScripting
    private let scheduler: Scheduling
    /// Preview (screen check): AKR_FAKE_LIST=<json> is read instead of the script, and nothing is changed.
    let fakeList: String?

    init(script: RotationScripting? = nil, scheduler: Scheduling = LaunchdScheduler(),
         fakeList: String? = ProcessInfo.processInfo.environment["AKR_FAKE_LIST"]) {
        self.fakeList = fakeList
        self.script = script ?? ScriptClient(listFile: fakeList)
        self.scheduler = scheduler
    }

    // MARK: derived state

    var preview: Bool { fakeList != nil }
    var ready: Bool { readiness?.ready ?? true }
    var busy: Bool { rotatingProfile != nil }
    var current: ProfileStatus? { profiles.first { $0.profile == selected } }
    var steps: [RotationStep] { tracker.steps }
    var result: RotationResult? { tracker.result }
    private var anyAuto: Bool { profiles.contains(where: \.auto) }
    /// Profile actions of the menus (rotation-app 14.4).
    func canRotate(_ p: ProfileStatus) -> Bool { ready && !busy && p.problem == nil && p.age_days != nil }
    var canChange: Bool { ready && !busy }

    /// Shown strip (rotation-app 15). AKR_FAKE_ALERT forces one for screen checks ("none" hides).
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
        return SchedulerPolicy.alert(launchd, anyAuto: anyAuto, checkTime: checkTime, error: schedulerError)
    }

    private func blockedInPreview() -> Bool {
        if preview { message = "미리보기에서는 바꾸지 않습니다" }
        return preview
    }

    private static func short(_ out: String) -> String {
        String(out.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
    }

    // MARK: reading

    func refresh() async {
        loading = true
        defer { loading = false }
        if !preview {
            let r = await Readiness.check()
            readiness = r
            if !r.ready {  // nothing to list until the tools are there (9.2)
                profiles = []
                loaded = true
                launchd = await scheduler.state()
                return
            }
        }
        async let listed = script.list()
        async let state = scheduler.state()
        let (code, out) = await listed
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
        launchd = await state
        loadLog()
        if let open = ProcessInfo.processInfo.environment["AKR_OPEN_SHEET"], sheet == nil, !openedSheet {
            openedSheet = true  // screen check: show a form once (rotation-app 8.5)
            sheet = open == "add" ? .add : selected.map { open == "delete" ? .delete($0) : .edit($0) }
        }
    }
    private var openedSheet = false

    func loadLog() {
        let text = (try? String(contentsOfFile: Config.logPath, encoding: .utf8)) ?? ""
        let all = text.split(separator: "\n").map(String.init)
        logLines = Array(all.suffix(400))
        lastRotations = LogParser.lastRotations(all)
    }

    // MARK: profiles (rotation-app 11, 12, 13). Each returns an error message, or nil when done.

    func addProfile(name: String, keyId: String, secret: String, region: String?, output: String?, period: Int,
                    auto: Bool, rotateNow: Bool) async -> String? {
        if preview { return "미리보기에서는 바꾸지 않습니다" }
        let (code, out) = await script.add(name: name, keyId: keyId, secret: secret, region: region, output: output,
                                           period: period, auto: auto)
        guard code == 0, let r = Shell.lastJSON(AddResponse.self, out) else { return ProfileForm.failure(out) }
        selected = r.profile
        await refresh()
        if rotateNow { rotate(r.profile) }  // the same path as [지금 교체], with its steps
        return nil
    }

    func editProfile(_ profile: String, rename: String?, region: String?, output: String?) async -> String? {
        if preview { return "미리보기에서는 바꾸지 않습니다" }
        let (code, out) = await script.edit(profile, rename: rename, region: region, output: output)
        guard code == 0, let r = Shell.lastJSON(EditResponse.self, out) else { return ProfileForm.failure(out) }
        selected = r.profile
        await refresh()
        return nil
    }

    func deleteProfile(_ profile: String, deleteKey: Bool) async -> String? {
        if preview { return "미리보기에서는 바꾸지 않습니다" }
        let (code, out) = await script.delete(profile, deleteKey: deleteKey)
        guard code == 0, Shell.lastJSON(DeleteResponse.self, out) != nil else { return ProfileForm.failure(out) }
        if stepsProfile == profile { stepsProfile = nil; tracker = RotationTracker() }
        selected = nil  // refresh picks the first profile
        await refresh()
        return nil
    }

    // MARK: settings (rotation-app 3, 6)

    func configure(_ profile: String, auto: Bool? = nil, period: Int? = nil) async {
        if blockedInPreview() { return }
        let (code, out) = await script.configure(profile, auto: auto, period: period)
        if code == 0, let r = Shell.lastJSON(ConfigureResponse.self, out),
           let i = profiles.firstIndex(where: { $0.profile == r.profile }) {
            profiles[i].auto = r.auto
            profiles[i].period_days = r.period_days
            message = nil
            if auto != nil { await syncScheduler() }  // rotation-app 3.2
        } else {
            message = "\(profile) 설정을 바꾸지 못했습니다: \(Self.short(out))"
        }
        loadLog()
    }

    func setCheckTime(_ value: String) async {
        if blockedInPreview() { return }
        let (code, out) = await script.setCheckTime(value)
        if code == 0, let r = Shell.lastJSON(CheckTimeResponse.self, out) {
            checkTime = r.check_time
            message = nil
            await syncScheduler()
        } else {
            message = "확인 시간을 바꾸지 못했습니다: \(Self.short(out))"
        }
        loadLog()
    }

    /// Make launchd match the settings (rotation-app 6.2); changes it only when it differs.
    func syncScheduler() async {
        if preview || !ready { return }
        await scheduler.removeLegacyJob()
        if SchedulerPolicy.inSync(launchd, anyAuto: anyAuto, checkTime: checkTime) { schedulerError = nil; return }
        let (hour, minute) = SchedulerPolicy.hourMinute(checkTime)
        schedulerError = await scheduler.apply(register: anyAuto, hour: hour, minute: minute, wasLoaded: launchd.loaded)
        launchd = await scheduler.state()
    }

    // MARK: small actions

    func copyName(_ profile: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(profile, forType: .string)
    }

    func installCommandLineTools() {
        Task { _ = await Shell.run("/usr/bin/xcode-select", ["--install"]) }
    }

    // MARK: rotation (rotation-app 4, 5, 7)

    /// Rotate one profile now and follow its log lines.
    func rotate(_ profile: String) {
        if blockedInPreview() { return }
        rotatingProfile = profile
        stepsProfile = profile
        logAlert = false
        tab = .rotate  // rotation-app 7.5
        tracker.begin()
        // Every line arrives on the main queue before the exit code, so finish() sees the last line.
        do {
            try script.rotate(profile,
                              onLine: { line in MainActor.assumeIsolated { self.handle(line) } },
                              onExit: { code in MainActor.assumeIsolated { self.finish(code) } })
        } catch {
            finish(-1)
            message = "스크립트를 실행하지 못했습니다: \(error.localizedDescription)"
        }
    }

    private func handle(_ line: String) {
        logLines.append(line)
        tracker.handle(line)
    }

    private func finish(_ code: Int32) {
        rotatingProfile = nil
        if tracker.finish(code: code), tab != .log { logAlert = true }
        Task { await refresh() }
    }
}
