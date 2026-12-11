import Foundation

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
