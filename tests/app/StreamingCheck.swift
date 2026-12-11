// Check for src/app/Services/Streaming.swift (rotation-app 4.7): every output line arrives before the exit callback,
// Korean text split across reads stays whole, and a last line without "\n" is delivered. Run: tests/app/run.sh
import Foundation

@main
struct StreamingCheck {
    static func main() {
        // LineSplitter: a 3-byte Hangul character split in the middle, and a trailing line without "\n".
        var s = LineSplitter()
        let bytes = Array("교체 완료\n끝".utf8)
        var got = s.append(Data(bytes[0..<2]))
        got += s.append(Data(bytes[2...]))
        if let last = s.finish() { got.append(last) }
        guard got == ["교체 완료", "끝"] else { fail("LineSplitter: \(got)") }

        // Streaming.run: the last line is printed right before exit, many times over.
        let script = CommandLine.arguments[1]
        let runs = 200
        var done = 0
        func start(_ n: Int) {
            var lines: [String] = []
            try! Streaming.run("/bin/sh", [script], onLine: { lines.append($0) }, onExit: { code in
                guard code == 0, lines.count == 4, lines.last?.hasSuffix("옛 키 AKIA****0001 비활성화 후 삭제. 교체 완료") == true else {
                    fail("run \(n): code \(code), lines \(lines)")
                }
                done += 1
                if n < runs { start(n + 1) } else { print("ok: LineSplitter, \(done) runs"); exit(0) }
            })
        }
        start(1)
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { fail("timeout after \(done) runs") }
        dispatchMain()
    }

    static func fail(_ msg: String) -> Never {
        print("FAIL: \(msg)")
        exit(1)
    }
}
