import Foundation

/// Everything the app asks of the rotation script (key-rotation design.md "명령줄"). The model depends on this
/// protocol, not on processes, so another implementation can stand in (preview, checks).
protocol RotationScripting {
    func list() async -> (Int32, String)
    func configure(_ profile: String, auto: Bool?, period: Int?) async -> (Int32, String)
    func setCheckTime(_ value: String) async -> (Int32, String)
    func add(name: String, keyId: String, secret: String, region: String?, output: String?, period: Int,
             auto: Bool) async -> (Int32, String)
    func edit(_ profile: String, rename: String?, region: String?, output: String?) async -> (Int32, String)
    func delete(_ profile: String, deleteKey: Bool) async -> (Int32, String)
    /// Rotate now, line by line; onExit comes after the last line, on the main queue.
    func rotate(_ profile: String, onLine: @escaping (String) -> Void, onExit: @escaping (Int32) -> Void) throws
}

/// The bundled script run with /usr/bin/python3. `listFile` (preview) is read instead of `--list --json`.
struct ScriptClient: RotationScripting {
    var listFile: String?

    private func run(_ args: [String], input: Data? = nil) async -> (Int32, String) {
        await Shell.run(Config.python, [Config.scriptPath] + args, input: input)
    }

    func list() async -> (Int32, String) {
        if let listFile { return await Shell.run("/bin/cat", [listFile]) }
        return await run(["--list", "--json"])
    }

    func configure(_ profile: String, auto: Bool?, period: Int?) async -> (Int32, String) {
        var args = ["--profile", profile, "--configure"]
        if let auto { args += ["--auto", auto ? "on" : "off"] }
        if let period { args += ["--period", String(period)] }
        return await run(args)
    }

    func setCheckTime(_ value: String) async -> (Int32, String) {
        await run(["--check-time", value])
    }

    /// The key goes to the script's standard input only (SEC-12), never to arguments or files.
    func add(name: String, keyId: String, secret: String, region: String?, output: String?, period: Int,
             auto: Bool) async -> (Int32, String) {
        var args = ["--profile", name, "--add", "--period", String(period), "--auto", auto ? "on" : "off"]
        if let region { args += ["--region", region] }
        if let output { args += ["--output", output] }
        let input = try? JSONSerialization.data(withJSONObject: ["aws_access_key_id": keyId, "aws_secret_access_key": secret])
        return await run(args, input: input)
    }

    /// Values nil = unchanged, "" = remove the setting.
    func edit(_ profile: String, rename: String?, region: String?, output: String?) async -> (Int32, String) {
        var args = ["--profile", profile, "--edit"]
        if let rename { args += ["--rename", rename] }
        if let region { args += ["--region", region.isEmpty ? "none" : region] }
        if let output { args += ["--output", output.isEmpty ? "none" : output] }
        return await run(args)
    }

    func delete(_ profile: String, deleteKey: Bool) async -> (Int32, String) {
        var args = ["--profile", profile, "--delete"]
        if deleteKey { args.append("--delete-key") }
        return await run(args)
    }

    func rotate(_ profile: String, onLine: @escaping (String) -> Void, onExit: @escaping (Int32) -> Void) throws {
        try Streaming.run(Config.python, [Config.scriptPath, "--profile", profile, "--force"], onLine: onLine, onExit: onExit)
    }
}
