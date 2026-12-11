// Runs a program and delivers its output line by line on the main queue, then its exit code (rotation-app 4.7).
// One background thread reads the pipe to EOF, so every line is queued on the main queue before the exit callback.
// Kept free of SwiftUI so tests/app/StreamingCheck.swift can build it alone.
import Foundation

/// Collects bytes and cuts them into lines at "\n". Works on bytes, so a UTF-8 character split across reads stays whole.
struct LineSplitter {
    private var pending = Data()

    mutating func append(_ data: Data) -> [String] {
        pending.append(data)
        var lines: [String] = []
        while let nl = pending.firstIndex(of: 0x0A) {
            lines.append(String(decoding: pending[pending.startIndex..<nl], as: UTF8.self))
            pending = Data(pending[pending.index(after: nl)...])
        }
        return lines
    }

    /// The last line when the output did not end with "\n".
    mutating func finish() -> String? {
        defer { pending = Data() }
        return pending.isEmpty ? nil : String(decoding: pending, as: UTF8.self)
    }
}

enum Streaming {
    /// Starts `exe args`; calls `onLine` for each output line (stdout and stderr) and finally `onExit` with the exit code,
    /// all on the main queue in that order. Throws (and calls nothing) if the program cannot be started.
    static func run(_ exe: String, _ args: [String], onLine: @escaping (String) -> Void,
                    onExit: @escaping (Int32) -> Void) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        // waitUntilExit() on a GCD thread can miss the exit under load and wait forever (2026-12-10);
        // the termination handler with a semaphore needs no run loop.
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        try p.run()
        let handle = pipe.fileHandleForReading
        DispatchQueue.global().async {
            var splitter = LineSplitter()
            while true {
                let data = handle.availableData  // blocks; empty only at EOF
                if data.isEmpty { break }
                let lines = splitter.append(data)
                if !lines.isEmpty { DispatchQueue.main.async { lines.forEach(onLine) } }
            }
            let last = splitter.finish()
            exited.wait()
            let code = p.terminationStatus
            DispatchQueue.main.async {  // queued after every line above
                if let last { onLine(last) }
                onExit(code)
            }
        }
    }
}
