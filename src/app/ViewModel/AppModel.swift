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
        startWatching()
    }

    // MARK: changes made outside the app (rotation-app 16)

    private var watcher: LogWatcher?
    private var ownOperations = 0        // actions of the app running now; their lines are shown by the action itself
    private var lastRead: Date?          // the last time the list was read
    private var pendingRead: Task<Void, Never>?  // waits quietSeconds after a finishing line
    private var readWhenIdle = false     // a finishing line came while the app was busy (16.5)

    private var policyState: AutoRefreshPolicy.State {
        .init(preview: preview, loaded: loaded, ready: ready, working: loading || busy || ownOperations > 0)
    }

    private func startWatching() {
        if preview { return }  // 16.7
        let w = LogWatcher(path: Config.logPath) { [weak self] lines in
            MainActor.assumeIsolated { self?.linesFromOutside(lines) }
        }
        w.start()
        watcher = w
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appBecameActive() }
        }
    }

    /// New lines of the log file (16.2, 16.3).
    private func linesFromOutside(_ lines: [String]) {
        if ownOperations > 0 || busy { return }  // the running action shows and reads its own lines
        logLines.append(contentsOf: lines)
        if logLines.count > 400 { logLines.removeFirst(logLines.count - 400) }
        // Any new line restarts the wait; a finishing line starts it.
        if pendingRead != nil || lines.contains(where: LogParser.isRefreshTrigger) {
            pendingRead?.cancel()
            pendingRead = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(AutoRefreshPolicy.quietSeconds * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                self.pendingRead = nil
                self.apply(AutoRefreshPolicy.onFinishingLine(self.policyState))
            }
        }
    }

    /// The window came to the front (16.4).
    private func appBecameActive() {
        watcher?.check()
        apply(AutoRefreshPolicy.onActivate(policyState, lastRead: lastRead))
    }

    private func apply(_ decision: AutoRefreshPolicy.Decision) {
        switch decision {
        case .now: Task { await refresh() }
        case .later: readWhenIdle = true
        case .never: break
        }
    }

    /// Runs an action of the app; the log lines it writes are not taken as changes from outside (16.2).
    private func own<T>(_ action: () async -> T) async -> T {
        ownOperations += 1
        let result = await action()
        endOwn()
        return result
    }

    private func endOwn() {
        loadLog()  // the action's lines are read here, so the watcher skips them
        ownOperations -= 1
        readIfWaiting()
    }

    /// One read after the work that held back a finishing line ends (16.5).
    private func readIfWaiting() {
        guard readWhenIdle, !loading, !busy, ownOperations == 0 else { return }
        readWhenIdle = false
        Task { await refresh() }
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
        readWhenIdle = false  // this read covers the finishing lines seen so far
        defer {
            loading = false
            lastRead = Date()
            readIfWaiting()
        }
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
        watcher?.skipToEnd()
    }

    // MARK: profiles (rotation-app 11, 12, 13). Each returns an error message, or nil when done.

    func addProfile(name: String, keyId: String, secret: String, region: String?, output: String?, period: Int,
                    auto: Bool, rotateNow: Bool) async -> String? {
        if preview { return "미리보기에서는 바꾸지 않습니다" }
        let (code, out) = await own { await script.add(name: name, keyId: keyId, secret: secret, region: region,
                                                       output: output, period: period, auto: auto) }
        guard code == 0, let r = Shell.lastJSON(AddResponse.self, out) else { return ProfileForm.failure(out) }
        selected = r.profile
        await refresh()
        if rotateNow { rotate(r.profile) }  // the same path as [지금 교체], with its steps
        return nil
    }

    func editProfile(_ profile: String, rename: String?, region: String?, output: String?) async -> String? {
        if preview { return "미리보기에서는 바꾸지 않습니다" }
        let (code, out) = await own { await script.edit(profile, rename: rename, region: region, output: output) }
        guard code == 0, let r = Shell.lastJSON(EditResponse.self, out) else { return ProfileForm.failure(out) }
        selected = r.profile
        await refresh()
        return nil
    }

    func deleteProfile(_ profile: String, deleteKey: Bool) async -> String? {
        if preview { return "미리보기에서는 바꾸지 않습니다" }
        let (code, out) = await own { await script.delete(profile, deleteKey: deleteKey) }
        guard code == 0, Shell.lastJSON(DeleteResponse.self, out) != nil else { return ProfileForm.failure(out) }
        if stepsProfile == profile { stepsProfile = nil; tracker = RotationTracker() }
        selected = nil  // refresh picks the first profile
        await refresh()
        return nil
    }

    // MARK: settings (rotation-app 3, 6)

    func configure(_ profile: String, auto: Bool? = nil, period: Int? = nil) async {
        if blockedInPreview() { return }
        let (code, out) = await own { await script.configure(profile, auto: auto, period: period) }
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
        let (code, out) = await own { await script.setCheckTime(value) }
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
        loadLog()  // the rotation's lines are read here, so the watcher skips them (16.2)
        rotatingProfile = nil
        if tracker.finish(code: code), tab != .log { logAlert = true }
        Task { await refresh() }
    }
}
