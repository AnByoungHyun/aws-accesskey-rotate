// Checks for the app logic that needs no window or process: RotationTracker (rotation-app 5), LogParser (5.8, 7)
// and SchedulerPolicy (6, 15). Run: tests/app/run.sh
import Foundation

@main
struct LogicCheck {
    static func main() {
        var failures = 0
        func check(_ ok: Bool, _ what: String, line: Int = #line) {
            if !ok { failures += 1; print("FAIL line \(line): \(what)") }
        }

        let t0 = Date(timeIntervalSince1970: 1_000_000)
        func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
        let ok: [(Double, String)] = [
            (1, "2026-12-10 10:30:00 [p] 현재 키 AKIA****0001 Active, 8일 지남(주기 7일, 교체 예정 2026-12-09)"),
            (2, "2026-12-10 10:30:01 [p] 새 키 AKIA****0002 만듦"),
            (13, "2026-12-10 10:30:12 [p] 새 키로 접속 확인"),
            (17, "2026-12-10 10:30:16 [p] 태그 붙임: ManageBy, AccessKey-CreateDate 2026-12-10, AccessKey-ExpireDate 2026-12-17, 키 설명"),
            (17, "2026-12-10 10:30:16 [p] 옛 키 AKIA****0001 비활성화 후 삭제. 교체 완료"),
        ]

        // 1. a whole rotation: every step done with its seconds, step 5 on exit 0, the success line
        var tr = RotationTracker()
        tr.begin(at: t0)
        check(tr.steps.map(\.state) == [.running, .waiting, .waiting, .waiting, .waiting], "begin")
        for (s, l) in ok { tr.handle(l, at: at(s)) }
        check(tr.steps[0..<4].allSatisfy { $0.state == .done }, "steps 1-4 done")
        check(tr.steps[4].state == .waiting, "step 5 waits for the exit code")
        check(tr.steps.map(\.seconds) == [1, 2, 13, 17, nil], "seconds \(tr.steps.map(\.seconds))")
        check(tr.finish(code: 0, at: at(18)) == false, "exit 0 is not a failure")
        check(tr.steps[4].state == .done && tr.steps[4].seconds == 18, "step 5 done")
        if case .success(let text) = tr.result {
            check(text == "교체 완료 · 새 키 AKIA****0002 · 옛 키 AKIA****0001 삭제 · 태그 붙임", "success text: \(text)")
        } else { check(false, "success expected") }

        // 2. new key does not work: the running step and step 5 fail, the line is the message
        tr.begin(at: t0)
        for (s, l) in ok.prefix(2) { tr.handle(l, at: at(s)) }
        tr.handle("2026-12-10 10:31:02 [p] 실패, 옛 키로 되돌림: 새 키의 사용자가 다릅니다", at: at(60))
        check(tr.steps[2].state == .failed && tr.steps[4].state == .failed, "failed at step 3")
        if case .failure(let text, let stopped) = tr.result {
            check(text.hasPrefix("[p] 실패, 옛 키로 되돌림") && !stopped, "failure: \(text)")
        } else { check(false, "failure expected") }
        check(tr.finish(code: 1, at: at(61)), "exit 1 is a failure")

        // 3. a guard stops the run at step 1
        tr.begin(at: t0)
        tr.handle("2026-12-10 10:30:00 [p] 중단: 키가 2개이거나 credentials 파일의 키와 다릅니다(...). 직접 확인하세요.", at: at(1))
        if case .failure(_, let stopped) = tr.result { check(stopped, "stopped") } else { check(false, "stop expected") }
        check(tr.steps[0].state == .failed, "step 1 failed")

        // 4. exit without a result line
        tr.begin(at: t0)
        tr.handle(ok[0].1, at: at(1))
        check(tr.finish(code: -1, at: at(2)), "no result is a failure")
        if case .failure(let text, _) = tr.result {
            check(text == "교체가 끝나지 않았습니다(종료 코드 -1). 기록을 확인하세요.", "no result: \(text)")
        } else { check(false, "failure expected") }

        // 5. tag warning is not a failure (no failure word)
        tr.begin(at: t0)
        for (s, l) in ok.prefix(3) { tr.handle(l, at: at(s)) }
        tr.handle("2026-12-10 10:30:16 [p] 경고: 태그를 붙이지 못했습니다(AccessDenied). 키 교체는 끝났습니다.", at: at(16))
        tr.handle(ok[4].1, at: at(17))
        tr.finish(code: 0, at: at(17))
        if case .success(let text) = tr.result { check(text.hasSuffix("· 태그 경고"), "tag warning: \(text)") }
        else { check(false, "success expected with a tag warning") }

        // 6. LogParser
        let log = ok.map(\.1) + ["2026-12-11 09:00:00 [q] 설정: 자동 교체 켜짐, 주기 7일", "2026-12-11 09:00:01 자동 교체가 켜진 프로파일이 없습니다"]
        let last = LogParser.lastRotations(log)
        check(last["p"]?.at == "2026-12-10 10:30" && last["p"]?.seconds == 16, "last rotation \(String(describing: last["p"]))")
        check(last["q"] == nil, "no rotation for q")
        check(LogParser.lines(of: "q", in: log).count == 1, "lines of q")
        check(LogParser.stripTime(ok[1].1) == "[p] 새 키 AKIA****0002 만듦", "stripTime")
        check(LogParser.match(ok[1].1, #"새 키 (\S+) 만듦"#) == "AKIA****0002", "match")
        check(LogParser.isFailure("[p] 오류: x") && !LogParser.isFailure(ok[3].1), "failure words")

        // 7. SchedulerPolicy
        var st = LaunchdState(loaded: true)
        st.script = Config.scriptPath; st.hour = 10; st.minute = 30; st.lastExit = "0"
        check(SchedulerPolicy.inSync(st, anyAuto: true, checkTime: "10:30"), "in sync")
        check(!SchedulerPolicy.inSync(st, anyAuto: true, checkTime: "09:00"), "other time")
        check(!SchedulerPolicy.inSync(st, anyAuto: false, checkTime: "10:30"), "registered but no auto profile")
        check(SchedulerPolicy.inSync(LaunchdState(), anyAuto: false, checkTime: "10:30"), "nothing wanted, nothing registered")
        check(SchedulerPolicy.alert(st, anyAuto: true, checkTime: "10:30", error: nil) == nil, "no strip")
        check(SchedulerPolicy.alert(LaunchdState(), anyAuto: true, checkTime: "10:30", error: nil) == .missing, "missing")
        var failed = st; failed.lastExit = "1"
        check(SchedulerPolicy.alert(failed, anyAuto: true, checkTime: "10:30", error: nil) == .failed("1"), "failed")
        var moved = failed; moved.script = "/elsewhere/rotate_host_key.py"
        check(SchedulerPolicy.alert(moved, anyAuto: true, checkTime: "09:00", error: nil) == .moved, "moved before missing and failed")
        check(SchedulerPolicy.alert(moved, anyAuto: true, checkTime: "09:00", error: "x") == .register("x"), "register first")
        check(SchedulerPolicy.hourMinute("09:45") == (9, 45) && SchedulerPolicy.hourMinute("bad") == (10, 30), "hourMinute")
        let plist = try! PropertyListSerialization.data(fromPropertyList: [
            "ProgramArguments": ["/usr/bin/python3", "/x/rotate_host_key.py", "--auto"],
            "StartCalendarInterval": ["Hour": 7, "Minute": 15]], format: .xml, options: 0)
        let parsed = SchedulerPolicy.parse(printCode: 0, printOutput: "\truns = 3\n\tlast exit code = 0\n", plist: plist)
        check(parsed.loaded && parsed.runs == 3 && parsed.lastExit == "0" && parsed.time == "07:15"
              && parsed.script == "/x/rotate_host_key.py", "parse \(parsed)")
        check(!SchedulerPolicy.parse(printCode: 113, printOutput: "", plist: plist).loaded, "not registered")

        // 16.3: lines that end a piece of work read the list again, lines in the middle of a rotation do not
        let triggers = [
            "2026-12-12 03:30:28 [dev] 옛 키 AKIA****0001 비활성화 후 삭제. 교체 완료",
            "2026-12-11 10:30:08 [dev] 교체하지 않음 (교체 예정 2026-12-17 01:27)",
            "2026-12-10 10:30:00 [p] 중단: 키가 2개이거나 credentials 파일의 키와 다릅니다(...). 직접 확인하세요.",
            "2026-12-10 10:31:02 [p] 실패, 옛 키로 되돌림: 새 키의 사용자가 다릅니다",
            "2026-12-12 03:27:34 [dev] 설정: 자동 교체 켜짐, 주기 1일",
            "2026-12-12 03:29:52 설정: 확인 시간 03:30",
            "2026-12-12 03:01:21 [ops] 등록: 계정 111111111111, IAM 사용자 ops, 키 AKIA****0003",
            "2026-12-12 03:04:10 [ops] 삭제: 이 Mac에서 프로파일을 지웠습니다(키 AKIA****0004, AWS 키 지움).",
            "2026-12-12 03:05:00 [new] 이름 변경: old → new, source_profile 0곳 함께 바꿈.",
            "2026-12-12 03:06:00 [new] 리전: 기본 → ap-northeast-2",
            "2026-12-12 03:06:00 [new] 출력: json → 기본",
            "2026-12-12 10:30:00 자동 교체가 켜진 프로파일이 없습니다",
        ]
        for l in triggers { check(LogParser.isRefreshTrigger(l), "trigger: \(l)") }
        for (_, l) in ok.dropLast() { check(!LogParser.isRefreshTrigger(l), "not a trigger: \(l)") }
        check(!LogParser.isRefreshTrigger("2026-12-12 03:04:10 [ops] IAM 키 AKIA****0004 삭제, 태그 지움"), "IAM delete line")

        // 16.3-16.5, 16.7: when the list is read by itself
        typealias P = AutoRefreshPolicy
        let idle = P.State(preview: false, loaded: true, ready: true, working: false)
        check(P.onFinishingLine(idle) == .now, "idle reads now")
        var w = idle; w.working = true
        check(P.onFinishingLine(w) == .later, "working reads later")
        var pv = idle; pv.preview = true
        check(P.onFinishingLine(pv) == .never, "preview never")
        var nr = idle; nr.ready = false
        check(P.onFinishingLine(nr) == .never, "setup not finished")
        var nl = idle; nl.loaded = false
        check(P.onFinishingLine(nl) == .never, "before the first read")
        check(P.onActivate(idle, lastRead: at(0), now: at(59)) == .never, "front within 60 s")
        check(P.onActivate(idle, lastRead: at(0), now: at(60)) == .now, "front after 60 s")
        check(P.onActivate(w, lastRead: at(0), now: at(300)) == .later, "front while working")
        check(P.onActivate(idle, lastRead: nil, now: at(300)) == .never, "front before the first read")

        if failures > 0 { print("\(failures) failed"); exit(1) }
        print("ok: logic checks")
    }
}
