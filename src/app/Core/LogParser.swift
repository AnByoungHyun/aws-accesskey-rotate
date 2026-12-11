import Foundation

/// Reading the script's log lines "YYYY-MM-DD HH:MM:SS [profile] message" (key-rotation design.md "로그 계약").
enum LogParser {
    /// The words that mean a rotation failed or stopped. Warnings never use them.
    static func isFailure(_ line: String) -> Bool {
        line.contains("실패") || line.contains("중단") || line.contains("오류")
    }

    /// The line without "YYYY-MM-DD HH:MM:SS ".
    static func stripTime(_ line: String) -> String {
        line.count > 20 ? String(line.dropFirst(20)) : line
    }

    /// The lines of one profile.
    static func lines(of profile: String, in lines: [String]) -> [String] {
        lines.filter { $0.dropFirst(20).hasPrefix("[\(profile)] ") }
    }

    /// The first capture group of a pattern, e.g. the key in "새 키 AKIA****ABCD 만듦".
    static func match(_ line: String, _ pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)), m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: line) else { return nil }
        return String(line[r])
    }

    /// For each profile: the last "교체 완료" line and the seconds from the "현재 키" line before it (rotation-app 5.8).
    static func lastRotations(_ lines: [String]) -> [String: LastRotation] {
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
}
