import Foundation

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
