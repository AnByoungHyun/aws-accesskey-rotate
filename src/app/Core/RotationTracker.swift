import Foundation

/// Progress of one rotation from the script's log lines (rotation-app 5). Pure state: no UI, no processes,
/// so it can be checked with recorded lines (tests/app/LogicCheck.swift).
struct RotationTracker {
    private(set) var steps: [RotationStep] = []
    private(set) var result: RotationResult?
    private var start = Date()
    private var newKey: String?, oldKey: String?, tagNote: String?

    /// Step 1 runs; the rest wait.
    mutating func begin(at now: Date = Date()) {
        self = RotationTracker()
        start = now
        steps = RotationStep.template
        steps[0].state = .running
    }

    /// One output line: a failure word ends the rotation, a step marker completes steps up to it (5.3, 5.5).
    mutating func handle(_ line: String, at now: Date = Date()) {
        if LogParser.isFailure(line) {
            if let i = steps.firstIndex(where: { $0.state == .running }) { steps[i].state = .failed }
            steps[4].state = .failed
            result = .failure(LogParser.stripTime(line), stopped: line.contains("중단"))
            return
        }
        if let key = LogParser.match(line, #"새 키 (\S+) 만듦"#) { newKey = key }
        if let key = LogParser.match(line, #"옛 키 (\S+) 비활성화"#) { oldKey = key }
        if line.contains("태그 붙임:") { tagNote = "태그 붙임" }
        if line.contains("경고: 태그") { tagNote = "태그 경고" }
        let seconds = elapsed(now)
        for i in 0..<4 where steps[i].state != .done && line.contains(steps[i].marker) {
            for j in 0...i where steps[j].state != .done { steps[j].state = .done; steps[j].seconds = seconds }
            if i < 3 { steps[i + 1].state = .running }
        }
    }

    /// The process ended. Exit 0 after step 4 completes step 5 (5.4); anything else fails (5.6).
    /// Returns true when the rotation failed or stopped.
    @discardableResult
    mutating func finish(code: Int32, at now: Date = Date()) -> Bool {
        if code == 0, steps.count == 5, steps[3].state == .done, result == nil {
            steps[4].state = .done
            steps[4].seconds = elapsed(now)
            var text = "교체 완료 · 새 키 \(newKey ?? "-") · 옛 키 \(oldKey ?? "-") 삭제"
            if let tagNote { text += " · \(tagNote)" }
            result = .success(text)
            return false
        }
        if result == nil {
            result = .failure("교체가 끝나지 않았습니다(종료 코드 \(code)). 기록을 확인하세요.", stopped: false)
        }
        if let i = steps.firstIndex(where: { $0.state == .running }) { steps[i].state = .failed }
        if steps.count == 5 { steps[4].state = .failed }
        return true
    }

    var running: RotationStep? { steps.first { $0.state == .running } }

    private func elapsed(_ now: Date) -> Int { Int(now.timeIntervalSince(start).rounded()) }
}
