import Foundation

/// When the list is read again by itself (rotation-app 16.3-16.5, 16.7). Pure decisions, checked by tests/app/LogicCheck.swift.
enum AutoRefreshPolicy {
    /// A finishing line waits this long for more lines before the list is read (16.3).
    static let quietSeconds: TimeInterval = 2
    /// The window coming to the front reads the list when the last read is older than this (16.4).
    static let staleSeconds: TimeInterval = 60

    enum Decision: Equatable {
        case now      // read the list now
        case later    // read it once the current work ends (16.5)
        case never    // do not read it
    }

    /// The state the decisions look at.
    struct State {
        var preview = false   // AKR_FAKE_LIST: never read by itself (16.7)
        var loaded = false    // the first read is done
        var ready = true      // setup finished (16.5)
        var working = false   // reading, rotating, or another action of the app is running (16.5)
    }

    /// After a finishing line written outside the app was followed by quietSeconds without lines.
    static func onFinishingLine(_ s: State) -> Decision {
        if s.preview || !s.loaded || !s.ready { return .never }
        return s.working ? .later : .now
    }

    /// When the window comes to the front.
    static func onActivate(_ s: State, lastRead: Date?, now: Date = Date()) -> Decision {
        guard let lastRead, now.timeIntervalSince(lastRead) >= staleSeconds else { return .never }
        return onFinishingLine(s)
    }
}
