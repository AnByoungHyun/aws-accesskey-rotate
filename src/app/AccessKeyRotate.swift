// AWS access key rotation app (AccessKey-Rotate).
// A window over src/rotate_host_key.py: lists every key profile (--list --json), changes each profile's
// auto rotation and period (--configure) and the daily check time (--check-time), rotates one profile (--force)
// with live progress, keeps the daily launchd check registered while some profile rotates automatically,
// and shows the log. The secret key never reaches this app.
// Build: src/app/build.sh (with Streaming.swift). The script is bundled in Contents/Resources, so the app works from any
// folder and on other Macs (DMG: src/app/package.sh).
import AppKit
import SwiftUI

// MARK: - Settings

enum Config {
    /// The rotation script bundled by build.sh (rotation-app 8.4).
    static let scriptPath = Bundle.main.path(forResource: "rotate_host_key", ofType: "py") ?? ""
    static let python = "/usr/bin/python3"
    static let awsCandidates = ["/usr/local/bin/aws", "/opt/homebrew/bin/aws", "/usr/local/aws-cli/aws"]  // same as the script
    static let awsInstallGuide = URL(string: "https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html")!
    static let label = "io.github.anbyounghyun.accesskey-rotate"
    /// Earlier label (up to 1.5.1). syncScheduler removes its job and plist so the check never runs twice.
    static let legacyLabel = "net.mzclab.accesskey-rotate"
    static var legacyLaunchAgent: String { "\(home)/Library/LaunchAgents/\(legacyLabel).plist" }
    static let home = FileManager.default.homeDirectoryForCurrentUser.path
    static let launchAgent = "\(home)/Library/LaunchAgents/\(label).plist"
    /// AKR_LOG=<file> reads another log for screen checks (rotation-app 8.5); the script always writes the real one.
    static let logPath = ProcessInfo.processInfo.environment["AKR_LOG"] ?? "\(home)/Library/Logs/accesskey-rotate.log"
    static let launchdLog = "\(home)/Library/Logs/accesskey-rotate.launchd.log"
    static let credentialsPath = "\(home)/.aws/credentials"

    /// LaunchAgent for this Mac, this app's script and the check time (rotation-app 6.2).
    static func launchAgentPlist(hour: Int, minute: Int) throws -> Data {
        let job: [String: Any] = [
            "Label": label,
            "ProgramArguments": [python, scriptPath, "--auto"],
            "StartCalendarInterval": ["Hour": hour, "Minute": minute],
            "StandardOutPath": launchdLog,
            "StandardErrorPath": launchdLog,
        ]
        return try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0)
    }
    static let defaultCheckTime = "10:30"
    /// Every 15 minutes of a day, the choices of the check time (key-rotation 12.2).
    static let checkTimes: [String] = (0..<96).map { String(format: "%02d:%02d", $0 / 4, ($0 % 4) * 15) }
    /// The official AWS icon bundled by build.sh (rotation-app 8.7); a drawn badge is used while it is missing.
    static let awsIconPath = ["png", "pdf", "svg"].lazy.compactMap { Bundle.main.path(forResource: "aws-icon", ofType: $0) }.first
    static let periods = [1, 7, 15, 30]
    static let dueMargin: TimeInterval = 3600  // same rule as the script (key-rotation 5.10)
}

// MARK: - Data

struct KeyInfo: Decodable { let id: String; let status: String; let created: String }

/// One item of `--list --json` (key-rotation design.md "목록 JSON").
struct ProfileStatus: Decodable, Identifiable {
    var profile: String
    var key_id: String?
    var auto: Bool
    var period_days: Int
    var account: String?
    var arn: String?
    var user: String?
    var keys: [KeyInfo]?
    var key_status: String?
    var created: String?
    var age_days: Int?
    var problem: String?
    var message: String?
    var region: String?
    var output: String?
    var referenced_by: [String]?

    var id: String { profile }
    var createdDate: Date? { created.flatMap { ISO8601DateFormatter().date(from: $0) } }
    /// Computed here so a period change shows at once without asking the script again.
    var dueDate: Date? { createdDate.map { $0.addingTimeInterval(Double(period_days) * 86400) } }
    var isDue: Bool { dueDate.map { Date() >= $0.addingTimeInterval(-Config.dueMargin) } ?? false }
    /// Calendar days from today to the due date (D-n in the list, rotation-app 1.4).
    var daysToDue: Int? {
        dueDate.flatMap {
            let cal = Calendar.current
            return cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: $0)).day
        }
    }
    var ageColor: Color {
        if let problem { return problem == "sts" ? .gray : .orange }
        return Fmt.ageColor(age_days ?? 0, period_days)
    }
    /// Help text of the status dot (rotation-app 1.3).
    var dotHelp: String {
        if let problem { return Problem.text(problem).label }
        let age = age_days ?? 0
        return age >= period_days ? "주기를 넘음" : Double(age) >= Double(period_days) * 0.8 ? "곧 교체" : "정상"
    }
}

struct ListResponse: Decodable { let profiles: [ProfileStatus]; let check_time: String? }
struct CheckTimeResponse: Decodable { let check_time: String }
struct AddResponse: Decodable { let profile: String }
struct EditResponse: Decodable { let profile: String; let references_updated: Int }
struct DeleteResponse: Decodable { let profile: String; let iam_key_deleted: Bool }

/// Which form sheet is open (rotation-app 11, 12, 13).
enum FormSheet: Identifiable {
    case add, edit(String), delete(String)
    var id: String {
        switch self {
        case .add: return "add"
        case .edit(let p): return "edit:" + p
        case .delete(let p): return "delete:" + p
        }
    }
}

/// Input rules shared with the script (key-rotation 9.2, 9.3, 10.2): returns a message or nil.
enum ProfileForm {
    static let outputs = ["json", "text", "table", "yaml", "yaml-stream"]
    static let regions: [(String, String)] = [
        ("ap-northeast-2", "서울"), ("ap-northeast-1", "도쿄"), ("ap-northeast-3", "오사카"), ("ap-southeast-1", "싱가포르"),
        ("ap-southeast-2", "시드니"), ("ap-south-1", "뭄바이"), ("us-east-1", "버지니아 북부"), ("us-east-2", "오하이오"),
        ("us-west-1", "캘리포니아 북부"), ("us-west-2", "오리건"), ("ca-central-1", "캐나다 중부"), ("eu-west-1", "아일랜드"),
        ("eu-west-2", "런던"), ("eu-central-1", "프랑크푸르트"), ("sa-east-1", "상파울루"),
    ]
    static func matches(_ s: String, _ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }
    static func nameError(_ name: String, taken: [String]) -> String? {
        if !matches(name, "^[A-Za-z0-9._-]{1,64}$") { return "영문·숫자·. _ - 1~64자만 쓸 수 있습니다" }
        if taken.contains(name) { return "이미 있는 프로파일입니다" }
        return nil
    }
    static func keyIdError(_ id: String) -> String? {
        matches(id, "^AKIA[A-Z0-9]{16}$") ? nil : "장기 액세스 키 ID(AKIA로 시작하는 20자)를 넣으세요"
    }
    static func secretError(_ secret: String) -> String? { secret.count == 40 ? nil : "비밀 액세스 키는 40자입니다" }
    static func regionError(_ region: String) -> String? {
        matches(region, "^[a-z]{2}(-[a-z]+)+-[0-9]$") ? nil : "리전 형식이 아닙니다(예: ap-northeast-2)"
    }
    /// The script's stop line ("... 중단: ...") without the time, or the first part of the output.
    static func failure(_ out: String) -> String {
        if let line = out.split(separator: "\n").last(where: { $0.contains("중단:") || $0.contains("오류:") }) {
            return Model.stripTime(String(line))
        }
        return String(out.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
    }
}
struct ConfigureResponse: Decodable { let profile: String; let auto: Bool; let period_days: Int }

struct LaunchdState {
    var loaded = false
    var runs: Int?
    var lastExit: String?
    var script: String?  // ProgramArguments[1] of the installed plist
    var hour: Int?       // StartCalendarInterval of the installed plist
    var minute: Int?
    var mismatch: Bool { loaded && script != nil && script != Config.scriptPath }
    var time: String? { hour.flatMap { h in minute.map { String(format: "%02d:%02d", h, $0) } } }
}

/// Problems of the daily check, shown as a strip only when there is one (rotation-app 15).
enum SchedulerAlert: Equatable {
    case register(String), moved, missing, failed(String)
}

enum DetailTab { case rotate, log }

/// What this Mac needs before the script can run (rotation-app 9).
struct Readiness {
    var clt = false
    var python: String?  // version, only checked when the Command Line Tools exist
    var aws: String?     // path
    var credentials = false
    var ready: Bool { clt && python != nil && aws != nil && credentials }

    static func check() async -> Readiness {
        let pretend = Set((ProcessInfo.processInfo.environment["AKR_PRETEND_MISSING"] ?? "")
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        var r = Readiness()
        if !pretend.contains("clt") {
            r.clt = (await Shell.run("/usr/bin/xcode-select", ["-p"])).0 == 0
        }
        if r.clt {  // without the tools /usr/bin/python3 would pop up the installer (9.6)
            let (code, out) = await Shell.run(Config.python, ["-c",
                "import sys; v = sys.version_info; sys.exit(3) if v < (3, 9) else print('%d.%d.%d' % v[:3])"])
            if code == 0 { r.python = out.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        if !pretend.contains("aws") {
            r.aws = Config.awsCandidates.first { FileManager.default.isExecutableFile(atPath: $0) }
        }
        r.credentials = !pretend.contains("credentials") && FileManager.default.fileExists(atPath: Config.credentialsPath)
        return r
    }
}

enum StepState { case waiting, running, done, failed }

struct RotationStep: Identifiable {
    let id: Int
    let title: String
    let doing: String   // status line while this step runs
    let marker: String  // log text that marks this step as done ("" = the exit code decides)
    var state: StepState = .waiting
    var seconds: Int?   // time from the start when it was done

    /// The five steps of a rotation (rotation-app design.md "진행 단계와 표시어").
    static let template: [RotationStep] = [
        RotationStep(id: 1, title: "현재 키 확인", doing: "현재 키를 확인하는 중", marker: "현재 키"),
        RotationStep(id: 2, title: "새 키 만들기", doing: "새 키를 만드는 중", marker: "만듦"),
        RotationStep(id: 3, title: "새 키로 접속 확인", doing: "새 키가 동작할 때까지 기다리는 중(최대 1분)", marker: "새 키로 접속 확인"),
        RotationStep(id: 4, title: "옛 키 비활성화·삭제", doing: "태그를 붙이고 옛 키를 지우는 중", marker: "교체 완료"),
        RotationStep(id: 5, title: "교체 완료", doing: "", marker: ""),
    ]
}

enum RotationResult { case success(String), failure(String, stopped: Bool) }

/// The last finished rotation of a profile, read from the log (rotation-app 5.8).
struct LastRotation { let at: String; let seconds: Int? }

// MARK: - Shell

struct Shell {
    /// Runs a program off the main thread and returns (exit code, stdout+stderr).
    /// input goes to its standard input (only the key JSON of a registration, rotation-app 11.5).
    static func run(_ exe: String, _ args: [String], input: Data? = nil) async -> (Int32, String) {
        await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = pipe
                let stdin = Pipe()
                p.standardInput = stdin
                let exited = DispatchSemaphore(value: 0)  // not waitUntilExit(): see Streaming.run
                p.terminationHandler = { _ in exited.signal() }
                do { try p.run() } catch {
                    cont.resume(returning: (-1, error.localizedDescription)); return
                }
                if let input { stdin.fileHandleForWriting.write(input) }
                try? stdin.fileHandleForWriting.close()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                exited.wait()
                cont.resume(returning: (p.terminationStatus, String(decoding: data, as: UTF8.self)))
            }
        }
    }

    /// The whole output as JSON (a multi-line preview file), else the last output line that starts with "{".
    static func lastJSON<T: Decodable>(_ type: T.Type, _ out: String) -> T? {
        if let whole = try? JSONDecoder().decode(type, from: Data(out.utf8)) { return whole }
        guard let line = out.split(separator: "\n").last(where: { $0.hasPrefix("{") }) else { return nil }
        return try? JSONDecoder().decode(type, from: Data(line.utf8))
    }
}

// MARK: - Model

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

// MARK: - Formatting

enum Fmt {
    static func make(_ format: String) -> DateFormatter {
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.dateFormat = format; return f
    }
    static let date = make("yyyy-MM-dd")
    static let dateTime = make("yyyy-MM-dd HH:mm")
    static func ageColor(_ age: Int, _ period: Int) -> Color {
        age >= period ? .red : Double(age) >= Double(period) * 0.8 ? .orange : .green
    }
}

enum Problem {
    /// Short label for the list, title and advice for the banner (key-rotation requirements 2.1-2.6).
    static func text(_ problem: String) -> (label: String, title: String, advice: String) {
        switch problem {
        case "sts": return ("접속 불가", "키로 접속할 수 없습니다",
                            "이미 지웠거나 비활성화된 키일 수 있습니다. 쓰지 않는 키라면 credentials 파일에서 이 프로파일을 지우세요.")
        case "not_user": return ("IAM 사용자 아님", "IAM 사용자 키가 아닙니다", "루트나 역할의 키는 교체하지 않습니다.")
        case "iam": return ("권한 확인 필요", "키 목록을 읽지 못했습니다",
                            "이 사용자에게 자기 키를 조회·생성·비활성·삭제할 권한이 있는지 확인하세요.")
        case "keys": return ("키 2개", "키가 2개이거나 credentials 파일의 키와 다릅니다",
                             "IAM 콘솔에서 쓰지 않는 키를 지운 뒤 새로 고치세요.")
        case "credentials": return ("비밀 키 줄 없음", "credentials 파일에 비밀 키 줄이 없습니다", "파일을 확인하세요.")
        case "shared": return ("공유된 키", "다른 프로파일도 같은 키를 씁니다", "한 프로파일만 남긴 뒤 교체하세요.")
        default: return ("확인 필요", "키 상태를 확인하세요", "")
        }
    }
}

// MARK: - Views

struct Card<Content: View>: View {
    let title: String
    let symbol: String
    var fill = false  // stretch to the space offered (equal-height row, log panel)
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: symbol).font(.headline)
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: fill ? .infinity : nil, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)))
    }
}

struct InfoRow<V: View>: View {
    let name: String
    var width: CGFloat = 78
    @ViewBuilder var value: V
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name).foregroundStyle(.secondary).frame(width: width, alignment: .leading)
            value
            Spacer(minLength: 0)
        }
        .font(.callout)
    }
}

struct Badge: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(.caption.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.15)))
            .foregroundStyle(color)
    }
}

struct AgeRing: View {
    let age: Int?
    let period: Int
    var body: some View {
        let color = age.map { Fmt.ageColor($0, period) } ?? .gray
        ZStack {
            Circle().stroke(Color.primary.opacity(0.08), lineWidth: 9)
            if let age {
                Circle().trim(from: 0, to: max(0.001, min(1, Double(age) / Double(period))))
                    .stroke(color, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            VStack(spacing: 1) {
                Text(age.map(String.init) ?? "-").font(.system(size: 28, weight: .bold, design: .rounded)).foregroundStyle(color)
                Text(age == nil ? "확인 불가" : "일 지남 / \(period)일").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(width: 90, height: 90)
    }
}

/// AWS icon: the official file when bundled (rotation-app 8.7), else a drawn badge of the same size.
struct AwsIcon: View {
    let size: CGFloat
    var body: some View {
        if let path = Config.awsIconPath, let image = NSImage(contentsOfFile: path) {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.23))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.23).fill(Color(red: 0.137, green: 0.184, blue: 0.243))
                VStack(spacing: size * 0.02) {
                    Text("aws").font(.system(size: size * 0.36, weight: .bold)).foregroundStyle(.white)
                    Circle().trim(from: 0.08, to: 0.42).stroke(Color(red: 1, green: 0.6, blue: 0), lineWidth: max(1.5, size * 0.07))
                        .frame(width: size * 0.5, height: size * 0.5).frame(height: size * 0.12, alignment: .bottom).clipped()
                        .offset(y: -size * 0.05)
                }
            }
            .frame(width: size, height: size)
        }
    }
}

/// Items of the profile menu: right click, (⋯) and the menu bar (rotation-app 14).
struct ProfileMenuItems: View {
    @ObservedObject var model: Model
    let p: ProfileStatus
    var shortcuts = false
    var body: some View {
        Button("지금 교체...") { model.selected = p.profile; model.confirmRotate = p.profile }
            .disabled(!model.canRotate(p))
        Button("편집...") { model.selected = p.profile; model.sheet = .edit(p.profile) }
            .keyboardShortcut(shortcuts ? KeyboardShortcut("e") : nil)
            .disabled(!model.canChange)
        Divider()
        Button("프로파일 이름 복사") { model.copyName(p.profile) }
        Divider()
        Button("삭제...", role: .destructive) { model.selected = p.profile; model.sheet = .delete(p.profile) }
            .keyboardShortcut(shortcuts ? KeyboardShortcut(.delete, modifiers: .command) : nil)
            .disabled(!model.canChange)
    }
}

/// The (⋯) button that opens the same menu.
struct MoreMenu: View {
    @ObservedObject var model: Model
    let p: ProfileStatus
    var body: some View {
        Menu { ProfileMenuItems(model: model, p: p) } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("프로파일 작업")
    }
}

// Sidebar: one row per key profile.
struct ProfileRow: View {
    @ObservedObject var model: Model
    let p: ProfileStatus
    @State private var hovering = false
    var body: some View {
        HStack(spacing: 9) {
            AwsIcon(size: 28)
                .overlay(alignment: .bottomTrailing) {
                    Circle().fill(p.ageColor).frame(width: 10, height: 10)
                        .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 2))
                        .offset(x: 3, y: 3).help(p.dotHelp)
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(p.profile).font(.body.weight(.medium)).lineLimit(1)
                sub.font(.caption).lineLimit(1)
            }
            Spacer(minLength: 4)
            if hovering {  // the (⋯) takes the place of the period while hovered, so the name keeps its width
                MoreMenu(model: model, p: p)
            } else if p.auto {  // secondary style turns white on a selected row
                Label("\(p.period_days)일", systemImage: "clock.arrow.circlepath").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
        .onHover { hovering = $0 }
    }
    /// rotation-app 1.4: rotating, problem, due, D-n, or the age.
    @ViewBuilder var sub: some View {
        if model.rotatingProfile == p.profile {
            Text("교체 중").foregroundStyle(.secondary)
        } else if let problem = p.problem {
            Text(Problem.text(problem).label).foregroundStyle(.secondary)
        } else if p.auto, p.isDue {
            Text("교체 대상").foregroundStyle(.red).fontWeight(.semibold)
        } else if p.auto, let days = p.daysToDue {
            Text(days <= 0 ? "D-day" : "D-\(days)").fontWeight(.semibold)
                .foregroundStyle(days <= 2 ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.secondary))
        } else {
            Text("\(p.age_days ?? 0)일 지남").foregroundStyle(.secondary)
        }
    }
}

struct Sidebar: View {
    @ObservedObject var model: Model
    var body: some View {
        List(selection: $model.selected) {
            Section {
                ForEach(model.profiles) { p in
                    ProfileRow(model: model, p: p).tag(p.profile)
                        .contextMenu { ProfileMenuItems(model: model, p: p) }
                }
            } header: {
                HStack {
                    Text("키 프로파일")
                    Spacer()
                    Button { model.sheet = .add } label: { Image(systemName: "plus") }
                        .buttonStyle(.borderless).help("새 프로파일 등록")
                        .disabled(!model.canChange)
                }
            }
        }
        .overlay {
            if let r = model.readiness, !r.ready {
                Text("처음 설정이 필요합니다").foregroundStyle(.secondary)
            } else if model.loaded && model.profiles.isEmpty {
                Text("액세스 키가 있는\n프로파일이 없습니다").multilineTextAlignment(.center).foregroundStyle(.secondary)
            } else if !model.loaded {
                ProgressView()
            }
        }
        .frame(width: 250)
    }
}

/// Daily check problems, only when there is one (rotation-app 15).
struct AlertStrip: View {
    @ObservedObject var model: Model
    var body: some View {
        if let alert = model.alert {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text(text(alert)).font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(action: { act(alert) }) { Text(button(alert)) }.controlSize(.small)
            }
            .foregroundStyle(Color(red: 0.55, green: 0.11, blue: 0.09))
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.red.opacity(0.12)))
        }
    }
    func text(_ a: SchedulerAlert) -> String {
        switch a {
        case .register(let out): return "자동 확인 등록을 바꾸지 못했습니다: \(out)"
        case .moved: return "자동 확인이 다른 위치의 스크립트를 실행합니다(앱을 옮겼거나 예전 설치가 남음)."
        case .missing: return "자동 확인이 설정과 다릅니다(등록 안 됨 또는 다른 시각)."
        case .failed(let code): return "마지막 자동 확인이 실패했습니다(종료 코드 \(code)). 실패한 프로파일의 최근 기록을 확인하세요."
        }
    }
    func button(_ a: SchedulerAlert) -> String {
        switch a {
        case .register: return "다시 시도"
        case .moved: return "이 앱으로 맞추기"
        case .missing: return "다시 등록"
        case .failed: return "최근 기록 보기"
        }
    }
    func act(_ a: SchedulerAlert) {
        if case .failed = a { model.tab = .log; return }
        Task { await model.syncScheduler() }
    }
}

struct ProblemBanner: View {
    @ObservedObject var model: Model
    let p: ProfileStatus
    var body: some View {
        if let problem = p.problem {
            let t = Problem.text(problem)
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Label(t.title, systemImage: "exclamationmark.triangle.fill").font(.callout.weight(.semibold))
                    if !t.advice.isEmpty { Text(t.advice).font(.callout) }
                    if let m = p.message { Text(m).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                }
                Spacer(minLength: 8)
                if problem == "sts" {  // rotation-app 2.6
                    Button("삭제...") { model.sheet = .delete(p.profile) }.foregroundStyle(.red).disabled(!model.canChange)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.15)))
        }
    }
}

struct ProfileCard: View {
    let p: ProfileStatus
    var body: some View {
        Card(title: "프로파일", symbol: "person.crop.square", fill: true) {
            VStack(alignment: .leading, spacing: 7) {
                InfoRow(name: "계정") { Text(p.account ?? "-").textSelection(.enabled) }
                InfoRow(name: "IAM 사용자") { Text(p.account == nil ? "-" : (p.user ?? "-")) }
                InfoRow(name: "기본 리전") {
                    if let r = p.region {
                        Text(r) + Text(ProfileForm.regions.first { $0.0 == r }.map { " \($0.1)" } ?? "")
                            .font(.caption).foregroundColor(.secondary)
                    } else {
                        Text("기본값").foregroundStyle(.secondary)
                    }
                }
                InfoRow(name: "출력 형식") { Text(p.output ?? "기본값").foregroundStyle(p.output == nil ? .secondary : .primary) }
                if let refs = p.referenced_by, !refs.isEmpty {
                    InfoRow(name: "참조") {
                        Text("프로파일 \(refs.count)개").foregroundStyle(.orange)
                            .help("source_profile로 이 프로파일을 쓰는 프로파일: " + refs.prefix(10).joined(separator: ", ")
                                  + (refs.count > 10 ? " 외 \(refs.count - 10)개" : ""))
                    }
                }
            }
            .lineLimit(1)
        }
    }
}

struct KeyCard: View {
    let p: ProfileStatus
    var body: some View {
        Card(title: "현재 키", symbol: "key.horizontal", fill: true) {
            HStack(alignment: .center, spacing: 14) {
                AgeRing(age: p.age_days, period: p.period_days)
                VStack(alignment: .leading, spacing: 7) {
                    InfoRow(name: "키 ID", width: 62) { Text(p.key_id ?? "-").font(.callout.monospaced()) }
                    InfoRow(name: "상태", width: 62) {
                        if let st = p.key_status { Badge(text: st, color: st == "Active" ? .green : .orange) } else { Text("-") }
                    }
                    InfoRow(name: "만든 날", width: 62) { Text(p.createdDate.map(Fmt.date.string) ?? "-") }
                    InfoRow(name: "교체 예정", width: 62) {
                        if p.isDue {
                            Text("주기 \(p.period_days)일을 넘음").foregroundStyle(.red)
                        } else {
                            Text(p.dueDate.map(Fmt.dateTime.string) ?? "-")
                        }
                    }
                }
                .lineLimit(1)
            }
        }
    }
}

/// One row: auto rotation | period | daily check time (rotation-app 3). Two rows when the window is narrow.
struct SettingsCard: View {
    @ObservedObject var model: Model
    let p: ProfileStatus
    var body: some View {
        Card(title: "교체 설정", symbol: "slider.horizontal.3") {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    auto
                    Divider().frame(height: 22)
                    period
                    Divider().frame(height: 22)
                    time
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 16) {
                        auto
                        Divider().frame(height: 22)
                        period
                    }
                    time
                }
            }
            .font(.callout)
            .disabled(model.busy)
        }
    }
    var auto: some View {
        HStack(spacing: 8) {
            Text("자동 교체").foregroundStyle(.secondary).fixedSize()
            Toggle("자동 교체", isOn: Binding(get: { p.auto }, set: { on in Task { await model.configure(p.profile, auto: on) } }))
                .toggleStyle(.switch).labelsHidden().controlSize(.small)
        }
    }
    var period: some View {
        HStack(spacing: 8) {
            Text("교체 주기").foregroundStyle(.secondary).fixedSize()
            Picker("교체 주기", selection: Binding(get: { p.period_days },
                                               set: { d in Task { await model.configure(p.profile, period: d) } })) {
                ForEach(Config.periods, id: \.self) { Text("\($0)일").tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
        }
    }
    var time: some View {
        HStack(spacing: 8) {
            Text("확인 시간(매일)").foregroundStyle(.secondary).fixedSize()
            Picker("확인 시간", selection: Binding(get: { model.checkTime },
                                               set: { t in Task { await model.setCheckTime(t) } })) {
                ForEach(Config.checkTimes, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden().fixedSize()
        }
    }
}

/// "지금 교체" and "최근 기록" as two tabs of one card (rotation-app 5, 7).
struct RotateLogCard: View {
    @ObservedObject var model: Model
    let p: ProfileStatus
    var lines: [String] {
        Array(model.logLines.filter { $0.dropFirst(20).hasPrefix("[\(p.profile)] ") }.suffix(60))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                tabButton(.rotate) {
                    Text("지금 교체")
                    if model.rotatingProfile == p.profile && model.tab == .log { ProgressView().controlSize(.mini) }
                }
                tabButton(.log) {
                    Text("최근 기록")
                    Text("\(lines.count)").font(.caption.weight(.medium))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(model.logAlert ? Color.red : Color.primary.opacity(0.08)))
                        .foregroundStyle(model.logAlert ? Color.white : Color.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 10)
            Divider()
            Group {
                if model.tab == .rotate { RotatePane(model: model, p: p) } else { LogPane(lines: lines, profile: p.profile) }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)))
    }
    func tabButton<L: View>(_ tab: DetailTab, @ViewBuilder label: () -> L) -> some View {
        let on = model.tab == tab
        return Button { model.tab = tab } label: {
            HStack(spacing: 6) { label() }
                .font(.callout.weight(on ? .semibold : .regular))
                .foregroundStyle(on ? .primary : .secondary)
                .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 8)
                .overlay(alignment: .bottom) { Rectangle().fill(on ? Color.accentColor : .clear).frame(height: 2) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct RotatePane: View {
    @ObservedObject var model: Model
    let p: ProfileStatus
    var mine: Bool { model.stepsProfile == p.profile }
    var steps: [RotationStep] { mine && !model.steps.isEmpty ? model.steps : RotationStep.template }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 16) {
                Text("새 키를 만들어 접속을 확인한 뒤 옛 키를 비활성화하고 지웁니다.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button { model.confirmRotate = p.profile } label: {
                    Label(model.rotatingProfile == p.profile ? "교체 중" : "지금 교체", systemImage: "arrow.triangle.2.circlepath")
                        .frame(minWidth: 96)
                }
                .controlSize(.large).buttonStyle(.borderedProminent)
                .disabled(!model.canRotate(p))
            }
            StepBar(steps: steps, failTitle: failTitle)
            statusLine
            if mine, case .failure = model.result {
                Button("최근 기록에서 자세히 보기 →") { model.tab = .log }.buttonStyle(.link).font(.callout)
            }
        }
    }
    var failTitle: String {
        if mine, case .failure(_, let stopped) = model.result { return stopped ? "교체 중단" : "교체 실패" }
        return "교체 실패"
    }
    /// rotation-app 5.4-5.8
    @ViewBuilder var statusLine: some View {
        let (text, tint): (String, Color?) = {
            if mine, model.rotatingProfile == p.profile, let running = model.steps.first(where: { $0.state == .running }) {
                return (running.doing, nil)
            }
            if mine, let r = model.result {
                switch r {
                case .success(let t): return (t, .green)
                case .failure(let t, _): return (t, .red)
                }
            }
            if p.problem != nil { return ("문제를 해결해야 교체할 수 있습니다.", nil) }
            let last = model.lastRotations[p.profile].map { r in
                "마지막 교체 \(r.at)" + (r.seconds.map { " · \($0)초" } ?? "")
            } ?? "교체 기록 없음"
            return ("\(last) · 교체하는 동안(약 30초) 이 프로파일을 쓰는 명령을 실행하지 마세요.", nil)
        }()
        HStack(spacing: 8) {
            if tint == .green { Image(systemName: "checkmark.circle.fill") }
            if tint == .red { Image(systemName: "xmark.octagon.fill") }
            if tint == nil, model.rotatingProfile == p.profile { ProgressView().controlSize(.small) }
            Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(.callout)
        .foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 8).fill((tint ?? .primary).opacity(tint == nil ? 0.05 : 0.12)))
    }
}

/// Five numbered circles joined by lines (rotation-app 5.1).
struct StepBar: View {
    let steps: [RotationStep]
    let failTitle: String
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { i, step in
                VStack(spacing: 5) {
                    ZStack {
                        HStack(spacing: 0) {  // half lines to the previous and next step
                            Rectangle().fill(i > 0 ? lineColor(step) : .clear).frame(height: 2)
                            Rectangle().fill(i + 1 < steps.count ? lineColor(steps[i + 1]) : .clear).frame(height: 2)
                        }
                        node(step)
                    }
                    .frame(height: 32)
                    Text(step.id == 5 && step.state == .failed ? failTitle : step.title)
                        .font(.caption.weight(step.state == .failed || (step.id == 5 && step.state == .done) ? .semibold : .regular))
                        .foregroundStyle(titleColor(step)).lineLimit(1)
                    Text(step.seconds.map { "\($0)초" } ?? " ").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
    func node(_ step: RotationStep) -> some View {
        let size: CGFloat = step.id == 5 ? 32 : 28
        return ZStack {
            switch step.state {
            case .waiting:
                Circle().fill(Color(nsColor: .controlBackgroundColor))
                Circle().stroke(Color.secondary.opacity(0.5), lineWidth: 2)
                if step.id == 5 { Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.secondary) }
                else { Text("\(step.id)").font(.callout.weight(.semibold)).foregroundStyle(.secondary) }
            case .running:
                Circle().fill(Color(nsColor: .controlBackgroundColor))
                Circle().stroke(Color.accentColor, lineWidth: 2)
                ProgressView().controlSize(.small)
            case .done:
                Circle().fill(Color.green)
                Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.white)
            case .failed:
                Circle().fill(Color.red)
                Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
    }
    func lineColor(_ step: RotationStep) -> Color {
        step.state == .waiting ? Color.secondary.opacity(0.25) : .green
    }
    func titleColor(_ step: RotationStep) -> Color {
        switch step.state {
        case .failed: return .red
        case .done: return step.id == 5 ? .green : .primary
        case .running: return .primary
        case .waiting: return .secondary
        }
    }
}

struct LogPane: View {
    let lines: [String]
    let profile: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // defaultScrollAnchor keeps the newest line in view without scrollTo, which could move outer scroll containers
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if lines.isEmpty {
                        Text("이 프로파일의 기록이 없습니다.").foregroundStyle(.secondary)
                    }
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        Text(line).foregroundStyle(color(line))
                    }
                }
                .font(.system(size: 12).monospacedDigit())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottom)
            .id(profile)  // a new scroll position per profile
            HStack {
                Text(Config.logPath.replacingOccurrences(of: Config.home, with: "~"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("콘솔에서 열기") {
                    NSWorkspace.shared.open([URL(fileURLWithPath: Config.logPath)],
                                            withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Console.app"),
                                            configuration: NSWorkspace.OpenConfiguration())
                }
                .controlSize(.small)
            }
        }
    }
    func color(_ line: String) -> Color {
        if line.contains("실패") || line.contains("중단") || line.contains("오류") { return .red }
        if line.contains("교체 완료") { return .green }
        return .primary
    }
}

// Shown instead of the detail until this Mac has what the script needs (rotation-app 9).
struct SetupCard: View {
    @ObservedObject var model: Model
    let r: Readiness
    var body: some View {
        Card(title: "처음 설정", symbol: "wrench.and.screwdriver") {
            Text("이 앱은 Python 3과 AWS CLI로 교체 스크립트를 실행합니다. 아래에서 빠진 것을 설치한 뒤 [다시 확인]을 누르세요.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            item(ok: r.clt && r.python != nil, title: "Xcode Command Line Tools (Python 3 포함)",
                 found: r.python.map { "Python \($0)" },
                 howTo: r.clt ? "Python 3.9 이상이 필요합니다. Command Line Tools를 다시 설치하세요." :
                    "설치 창이 뜨면 [설치]를 누르세요. 몇 분 걸립니다.") {
                Button("설치 시작") { model.installCommandLineTools() }
            }
            item(ok: r.aws != nil, title: "AWS CLI v2", found: r.aws,
                 howTo: "안내 페이지에서 macOS용 설치 파일(pkg)을 받아 설치하세요.") {
                Button("설치 안내 열기") { NSWorkspace.shared.open(Config.awsInstallGuide) }
            }
            item(ok: r.credentials, title: "AWS 자격 증명 파일 (~/.aws/credentials)", found: r.credentials ? "있음" : nil,
                 howTo: "터미널에서 aws configure --profile <이름>으로 액세스 키를 넣으세요.") { EmptyView() }
            HStack {
                Spacer()
                Button {
                    Task { await model.refresh() }
                } label: { Label("다시 확인", systemImage: "arrow.clockwise") }
                .buttonStyle(.borderedProminent).disabled(model.loading)
            }
        }
    }

    func item<B: View>(ok: Bool, title: String, found: String?, howTo: String, @ViewBuilder button: () -> B) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(ok ? .green : .red).font(.title3)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout.weight(.semibold))
                if ok {
                    Text(found ?? "있음").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                } else {
                    Text(howTo).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    button().controlSize(.small)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Forms (rotation-app 11, 12)

struct FieldRow<C: View>: View {
    let name: String
    var error: String? = nil
    @ViewBuilder var content: C
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(name).frame(width: 110, alignment: .trailing)
            VStack(alignment: .leading, spacing: 3) {
                content
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
            }
        }
    }
}

/// Region picker: a list, "지정 안 함" ("") or "직접 입력" (free text).
struct RegionField: View {
    @Binding var choice: String  // "", a region, or "custom"
    @Binding var custom: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("기본 리전", selection: $choice) {
                Text("지정 안 함").tag("")
                ForEach(ProfileForm.regions, id: \.0) { r in Text("\(r.0) (\(r.1))").tag(r.0) }
                Text("직접 입력").tag("custom")
            }
            .labelsHidden().fixedSize().frame(width: 280, alignment: .leading)
            if choice == "custom" {
                TextField("예: eu-north-1", text: $custom).frame(width: 280)
            }
        }
    }
    var value: String { choice == "custom" ? custom.trimmingCharacters(in: .whitespaces) : choice }
    static func split(_ region: String?) -> (String, String) {
        guard let region, !region.isEmpty else { return ("", "") }
        return ProfileForm.regions.contains(where: { $0.0 == region }) ? (region, "") : ("custom", region)
    }
}

struct OutputField: View {
    @Binding var output: String
    var body: some View {
        Picker("출력 형식", selection: $output) {
            Text("지정 안 함").tag("")
            ForEach(ProfileForm.outputs, id: \.self) { Text($0).tag($0) }
        }
        .labelsHidden().fixedSize().frame(width: 280, alignment: .leading)
    }
}

struct AddProfileSheet: View {
    @ObservedObject var model: Model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var keyId = ""
    @State private var secret = ""
    @State private var regionChoice = "ap-northeast-2"
    @State private var regionCustom = ""
    @State private var output = "json"
    @State private var period = 30
    @State private var auto = true
    @State private var rotateNow = true
    @State private var busy = false
    @State private var failure: String?

    var region: String { RegionField(choice: $regionChoice, custom: $regionCustom).value }
    var nameError: String? { name.isEmpty ? nil : ProfileForm.nameError(name, taken: model.profiles.map(\.profile)) }
    var keyError: String? { keyId.isEmpty ? nil : ProfileForm.keyIdError(keyId) }
    var secretError: String? { secret.isEmpty ? nil : ProfileForm.secretError(secret) }
    var regionError: String? { regionChoice == "custom" ? ProfileForm.regionError(region) : nil }
    var ready: Bool {
        !name.isEmpty && !keyId.isEmpty && !secret.isEmpty
            && nameError == nil && keyError == nil && secretError == nil && regionError == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("새 프로파일 등록").font(.title3.weight(.semibold))
            Text("IAM 콘솔 등에서 받은 액세스 키를 등록하면 접속을 확인한 뒤 credentials·config에 넣고 교체 관리 대상으로 삼습니다.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            FieldRow(name: "프로파일 이름", error: nameError) { TextField("예: my-admin", text: $name).frame(width: 280) }
            FieldRow(name: "액세스 키 ID", error: keyError) {
                TextField("AKIA...", text: $keyId).font(.body.monospaced()).frame(width: 280)
            }
            FieldRow(name: "비밀 액세스 키", error: secretError) { SecureField("40자", text: $secret).frame(width: 280) }
            FieldRow(name: "기본 리전", error: regionError) { RegionField(choice: $regionChoice, custom: $regionCustom) }
            FieldRow(name: "출력 형식") { OutputField(output: $output) }
            FieldRow(name: "교체 주기") {
                Picker("교체 주기", selection: $period) {
                    ForEach(Config.periods, id: \.self) { Text("\($0)일").tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().frame(width: 280, alignment: .leading)
            }
            FieldRow(name: "자동 교체") { Toggle("켜기", isOn: $auto).toggleStyle(.switch) }
            FieldRow(name: "") {
                VStack(alignment: .leading, spacing: 3) {
                    Toggle("등록 후 바로 한 번 교체", isOn: $rotateNow)
                    Text("붙여넣은 키는 콘솔·클립보드·CSV에 노출돼 있을 수 있어 바로 교체를 권합니다. 이 키를 다른 PC나 CI에서도 쓰면 끄세요.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).frame(width: 380, alignment: .leading)
                }
            }
            if let failure { Label(failure, systemImage: "xmark.octagon.fill").font(.callout).foregroundStyle(.red) }
            HStack {
                if busy { ProgressView().controlSize(.small); Text("접속을 확인하는 중입니다").font(.callout).foregroundStyle(.secondary) }
                Spacer()
                Button("취소") { secret = ""; dismiss() }.keyboardShortcut(.cancelAction)
                Button("등록") { Task { await submit() } }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(!ready || busy)
            }
        }
        .padding(24)
        .frame(width: 560)
        .disabled(busy)
    }

    func submit() async {
        busy = true
        failure = nil
        let error = await model.addProfile(name: name, keyId: keyId, secret: secret, region: region.isEmpty ? nil : region,
                                           output: output.isEmpty ? nil : output, period: period, auto: auto,
                                           rotateNow: rotateNow)
        secret = ""  // the secret leaves this window whatever happened (rotation-app 11.6)
        busy = false
        if let error { failure = error } else { dismiss() }
    }
}

struct EditProfileSheet: View {
    @ObservedObject var model: Model
    let p: ProfileStatus
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var regionChoice = ""
    @State private var regionCustom = ""
    @State private var output = ""
    @State private var busy = false
    @State private var failure: String?
    @State private var confirming = false

    var region: String { RegionField(choice: $regionChoice, custom: $regionCustom).value }
    var refs: Int { p.referenced_by?.count ?? 0 }
    var renamed: Bool { name != p.profile }
    var nameError: String? {
        renamed ? ProfileForm.nameError(name, taken: model.profiles.map(\.profile)) : nil
    }
    var regionError: String? { regionChoice == "custom" ? ProfileForm.regionError(region) : nil }
    var changed: Bool { renamed || region != (p.region ?? "") || output != (p.output ?? "") }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("프로파일 편집: \(p.profile)").font(.title3.weight(.semibold))
            FieldRow(name: "프로파일 이름", error: nameError) {
                VStack(alignment: .leading, spacing: 3) {
                    TextField("", text: $name).frame(width: 280)
                    if renamed && refs > 0 {
                        Label("이 이름을 source_profile로 쓰는 프로파일 \(refs)개도 함께 바뀝니다", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
            }
            FieldRow(name: "기본 리전", error: regionError) { RegionField(choice: $regionChoice, custom: $regionCustom) }
            FieldRow(name: "출력 형식") { OutputField(output: $output) }
            if let failure { Label(failure, systemImage: "xmark.octagon.fill").font(.callout).foregroundStyle(.red) }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("저장") { if renamed { confirming = true } else { Task { await save() } } }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(!changed || nameError != nil || regionError != nil || busy)
            }
        }
        .padding(24)
        .frame(width: 520)
        .disabled(busy)
        .onAppear {
            name = p.profile
            (regionChoice, regionCustom) = RegionField.split(p.region)
            output = p.output ?? ""
        }
        .confirmationDialog("\(p.profile)의 이름을 \(name)(으)로 바꿀까요?", isPresented: $confirming) {
            Button("바꾸기", role: .destructive) { Task { await save() } }
            Button("취소", role: .cancel) {}
        } message: {
            Text("source_profile \(refs)곳도 함께 바뀝니다. Terraform이나 스크립트처럼 이 이름을 쓰는 외부 도구는 직접 고쳐야 합니다.")
        }
    }

    func save() async {
        busy = true
        failure = nil
        let error = await model.editProfile(p.profile, rename: renamed ? name : nil,
                                            region: region != (p.region ?? "") ? region : nil,
                                            output: output != (p.output ?? "") ? output : nil)
        busy = false
        if let error { failure = error } else { dismiss() }
    }
}

struct DeleteProfileSheet: View {
    @ObservedObject var model: Model
    let p: ProfileStatus
    @Environment(\.dismiss) private var dismiss
    @State private var deleteKey = false
    @State private var typed = ""
    @State private var busy = false
    @State private var failure: String?

    var refs: Int { p.referenced_by?.count ?? 0 }
    /// The key itself must reach AWS to delete itself (key-rotation 11.5).
    var keyUsable: Bool { !["sts", "not_user", "iam"].contains(p.problem ?? "") }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("프로파일 삭제: \(p.profile)").font(.title3.weight(.semibold))
            Text("이 Mac의 credentials·config·앱 설정에서 \(p.profile)를 지웁니다. 지운 비밀 키는 되돌릴 수 없습니다.")
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 4) {
                Toggle("AWS의 IAM 액세스 키(\(p.key_id ?? "-"))도 삭제", isOn: $deleteKey)
                    .toggleStyle(.checkbox).disabled(!keyUsable)
                Group {
                    if !keyUsable {
                        Text("키로 AWS에 접속할 수 없어 AWS 키는 지울 수 없습니다.")
                    } else if deleteKey {
                        Text("이 키를 쓰는 모든 곳의 접속이 끊깁니다.").foregroundStyle(.orange)
                    } else {
                        Text("키는 AWS에 남습니다. 쓰지 않는 키라면 IAM 콘솔에서 지우세요.")
                    }
                }
                .font(.caption).foregroundStyle(.secondary).padding(.leading, 20)
            }
            if p.problem == "shared" {
                Label("같은 키를 쓰는 다른 프로파일이 있습니다. AWS 키를 지우면 그 프로파일도 접속할 수 없게 됩니다.",
                      systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
            }
            if refs > 0 {
                Label("다른 프로파일 \(refs)개가 이 프로파일을 source_profile로 써서 지울 수 없습니다.",
                      systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("확인을 위해 프로파일 이름을 입력하세요").font(.callout)
                TextField(p.profile, text: $typed).frame(width: 280).disabled(refs > 0)
            }
            if let failure { Label(failure, systemImage: "xmark.octagon.fill").font(.callout).foregroundStyle(.red) }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("삭제", role: .destructive) { Task { await delete() } }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled(refs > 0 || typed != p.profile || busy)
            }
        }
        .padding(24)
        .frame(width: 520)
        .disabled(busy)
    }

    func delete() async {
        busy = true
        failure = nil
        let error = await model.deleteProfile(p.profile, deleteKey: deleteKey && keyUsable)
        busy = false
        if let error { failure = error } else { dismiss() }
    }
}

struct ProfileDetail: View {
    @ObservedObject var model: Model
    let p: ProfileStatus
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ProblemBanner(model: model, p: p)
            HStack(alignment: .top, spacing: 14) {
                ProfileCard(p: p).frame(minWidth: 240, maxWidth: .infinity)
                KeyCard(p: p).frame(minWidth: 330, maxWidth: .infinity)
            }
            .fixedSize(horizontal: false, vertical: true)
            SettingsCard(model: model, p: p)
            RotateLogCard(model: model, p: p)
        }
    }
}

struct DetailHeader: View {
    @ObservedObject var model: Model
    var body: some View {
        HStack(spacing: 12) {
            AwsIcon(size: 44)  // also while loading and on the setup screen (the Dock icon stays the app icon)
            Text(model.ready ? (model.current?.profile ?? "AWS 액세스 키 교체") : "처음 설정").font(.title2.weight(.semibold))
            if let p = model.current, model.ready { MoreMenu(model: model, p: p) }
            Spacer()
            if model.loading { ProgressView().controlSize(.small) }
            Button {
                Task { await model.refresh() }
            } label: { Label("새로 고침", systemImage: "arrow.clockwise") }
            .disabled(model.loading || model.busy)
        }
    }
}

struct ContentView: View {
    @ObservedObject var model: Model
    var body: some View {
        HStack(spacing: 0) {
            Sidebar(model: model)
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                AlertStrip(model: model)
                DetailHeader(model: model)
                if let f = model.fakeList {
                    Label("미리보기: \((f as NSString).lastPathComponent)", systemImage: "eye")
                        .font(.callout.weight(.medium)).foregroundStyle(.purple)
                }
                if let e = model.loadError {
                    Label(e, systemImage: "exclamationmark.triangle.fill").font(.callout)
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.15)))
                }
                if let m = model.message {
                    Label(m, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.red)
                }
                if let r = model.readiness, !r.ready {
                    SetupCard(model: model, r: r)
                    Spacer()
                } else if let p = model.current {
                    ProfileDetail(model: model, p: p)
                } else {
                    Spacer()
                    Text(model.loaded ? "왼쪽에서 프로파일을 고르세요" : "프로파일을 읽는 중입니다")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    Spacer()
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 900, minHeight: 640)
        .task { await model.refresh() }
        .confirmationDialog(model.confirmRotate.map { "\($0)의 액세스 키를 지금 교체할까요?" } ?? "",
                            isPresented: Binding(get: { model.confirmRotate != nil }, set: { if !$0 { model.confirmRotate = nil } }),
                            presenting: model.confirmRotate) { name in
            Button("교체", role: .destructive) { model.rotate(name) }
            Button("취소", role: .cancel) {}
        } message: { name in
            let key = model.profiles.first { $0.profile == name }?.key_id ?? "-"
            Text("새 키를 만들고 옛 키(\(key))를 지웁니다. 이 키를 쓰는 다른 곳이 있으면 접속이 끊깁니다.")
        }
        .sheet(item: $model.sheet) { which in
            switch which {
            case .add: AddProfileSheet(model: model)
            case .edit(let name):
                if let p = model.profiles.first(where: { $0.profile == name }) { EditProfileSheet(model: model, p: p) }
            case .delete(let name):
                if let p = model.profiles.first(where: { $0.profile == name }) { DeleteProfileSheet(model: model, p: p) }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Screen check: with AKR_SHOW_EVERYWHERE=1 the window joins every Space (also next to
    /// full-screen apps) and comes to the front, so it is drawn and can be captured wherever the operator is working.
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard ProcessInfo.processInfo.environment["AKR_SHOW_EVERYWHERE"] == "1" else { return }
        // AKR_WINDOW_SIZE=900x640 checks the smallest window (rotation-app 8.1)
        let size = ProcessInfo.processInfo.environment["AKR_WINDOW_SIZE"]?.split(separator: "x").compactMap { Double($0) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            for w in NSApp.windows where w.frame.height > 300 {
                if let size, size.count == 2 { w.setContentSize(NSSize(width: size[0], height: size[1])) }
                w.collectionBehavior.insert([.canJoinAllSpaces, .fullScreenAuxiliary])
                w.orderFrontRegardless()
            }
        }
    }
}

/// Menu bar "프로파일" (rotation-app 14.3).
struct ProfileCommands: Commands {
    @ObservedObject var model: Model
    var body: some Commands {
        CommandGroup(replacing: .newItem) {}
        CommandMenu("프로파일") {
            Button("새 프로파일...") { model.sheet = .add }
                .keyboardShortcut("n").disabled(!model.canChange)
            Divider()
            if let p = model.current, model.ready {
                ProfileMenuItems(model: model, p: p, shortcuts: true)
            }
            Divider()
            Button("새로 고침") { Task { await model.refresh() } }
                .keyboardShortcut("r").disabled(model.loading || model.busy)
        }
    }
}

@main
struct AccessKeyRotateApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = Model()
    var body: some Scene {
        Window("AWS 액세스 키 교체", id: "main") { ContentView(model: model) }
            .windowResizability(.contentMinSize)
            .defaultSize(width: 1080, height: 760)
            .commands { ProfileCommands(model: model) }
    }
}
