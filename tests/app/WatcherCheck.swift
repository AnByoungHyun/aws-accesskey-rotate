// Checks LogWatcher (rotation-app 16.1, 16.6) on a temporary file: added lines, a half-written line,
// skipToEnd, a file cut short, a removed and recreated file, a file that appears later. Run: tests/app/run.sh
import Foundation

@main
struct WatcherCheck {
    static func main() {
        var failures = 0
        func check(_ ok: Bool, _ what: String, line: Int = #line) {
            if !ok { failures += 1; print("FAIL line \(line): \(what)") }
        }
        func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        func append(_ path: String, _ text: String) {
            let h = FileHandle(forWritingAtPath: path)!
            h.seekToEndOfFile(); h.write(text.data(using: .utf8)!); h.closeFile()
        }

        let dir = NSTemporaryDirectory() + "akr-watcher-\(getpid())"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = dir + "/accesskey-rotate.log"
        FileManager.default.createFile(atPath: path, contents: "old 1\nold 2\n".data(using: .utf8))

        var got: [String] = []
        let w = LogWatcher(path: path) { got += $0 }
        w.start()
        wait(0.3)
        check(got.isEmpty, "lines already there are skipped: \(got)")

        append(path, "new 1\nnew 2\nhalf")
        wait(0.5)
        check(got == ["new 1", "new 2"], "added lines, half line kept back: \(got)")
        append(path, " done\n")
        wait(0.5)
        check(got.last == "half done", "half line completed: \(got)")

        append(path, "seen by the app\n")
        w.skipToEnd()
        wait(0.5)
        check(got.count == 3, "skipToEnd: \(got)")

        try! "cut\n".write(toFile: path, atomically: false, encoding: .utf8)  // cut short
        wait(0.5)
        check(got.last == "cut", "file cut short read from the start: \(got)")

        try! FileManager.default.removeItem(atPath: path)
        wait(0.3)
        FileManager.default.createFile(atPath: path, contents: "recreated\n".data(using: .utf8))
        w.check()  // the app checks again when it comes to the front; the timer would do it within 5 s
        wait(0.5)
        check(got.last == "recreated", "recreated file followed: \(got)")
        append(path, "after recreate\n")
        wait(0.5)
        check(got.last == "after recreate", "new file watched: \(got)")
        w.stop()

        let later = dir + "/later.log"
        var got2: [String] = []
        let w2 = LogWatcher(path: later) { got2 += $0 }
        w2.start()
        FileManager.default.createFile(atPath: later, contents: "first line\n".data(using: .utf8))
        wait(5.6)
        check(got2 == ["first line"], "file that appears later: \(got2)")
        w2.stop()

        if failures > 0 { print("\(failures) failed"); exit(1) }
        print("ok: log watcher")
    }
}
