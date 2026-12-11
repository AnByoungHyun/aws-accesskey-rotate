import Foundation
import SwiftUI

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
            return LogParser.stripTime(String(line))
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
