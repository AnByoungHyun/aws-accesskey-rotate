// Follows the log file while the app is open and hands over the lines added to it (rotation-app 16.1, 16.6).
// It only reads the file. Kept free of SwiftUI so tests/app/WatcherCheck.swift can build it with Streaming.swift.
import Foundation

final class LogWatcher {
    private let path: String
    private let onLines: ([String]) -> Void
    private var fd: Int32 = -1
    private var source: DispatchSourceFileSystemObject?
    private var retry: Timer?
    private var offset: UInt64 = 0
    private var splitter = LineSplitter()

    /// onLines runs on the main queue with the complete lines added since the last read.
    init(path: String, onLines: @escaping ([String]) -> Void) {
        self.path = path
        self.onLines = onLines
    }

    deinit { stop() }

    /// Start following. Lines already in the file are skipped (the app reads them itself).
    func start() {
        if !open(fromEnd: true) { scheduleRetry() }
    }

    func stop() {
        retry?.invalidate(); retry = nil
        source?.cancel(); source = nil  // the cancel handler closes the file
        fd = -1
    }

    /// Everything written so far counts as read (after the app read the whole file itself).
    func skipToEnd() {
        guard fd >= 0 else { return }
        offset = fileSize()
        splitter = LineSplitter()
    }

    /// Read what is new now, or try to open the file again if it is not open (window came to the front).
    func check() {
        if fd >= 0 { readNew() } else if open(fromEnd: false) { readNew() }
    }

    // MARK: private

    @discardableResult
    private func open(fromEnd: Bool) -> Bool {
        let f = Darwin.open(path, O_RDONLY | O_EVTONLY)
        guard f >= 0 else { return false }
        retry?.invalidate(); retry = nil
        fd = f
        splitter = LineSplitter()
        offset = fromEnd ? fileSize() : 0
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: f,
                                                           eventMask: [.extend, .write, .delete, .rename, .revoke],
                                                           queue: .main)
        s.setEventHandler { [weak self] in
            guard let self else { return }
            let events = s.data
            if events.contains(.delete) || events.contains(.rename) || events.contains(.revoke) {
                self.readNew()   // lines written just before the file went away
                self.reopen()
            } else {
                self.readNew()
            }
        }
        s.setCancelHandler { Darwin.close(f) }
        source = s
        s.resume()
        return true
    }

    /// The file was removed or replaced: follow the new file from its start, or wait for it (16.6).
    private func reopen() {
        source?.cancel(); source = nil
        fd = -1
        if open(fromEnd: false) { readNew() } else { scheduleRetry() }
    }

    private func scheduleRetry() {
        guard retry == nil else { return }
        retry = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self, self.open(fromEnd: false) else { return }
            self.readNew()
        }
    }

    private func fileSize() -> UInt64 {
        var st = stat()
        return fstat(fd, &st) == 0 ? UInt64(st.st_size) : 0
    }

    private func readNew() {
        guard fd >= 0 else { return }
        let size = fileSize()
        if size < offset {  // the file was cut short: read it again from the start
            offset = 0
            splitter = LineSplitter()
        }
        guard size > offset else { return }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard (try? h.seek(toOffset: offset)) != nil,
              let data = try? h.read(upToCount: Int(size - offset)), !data.isEmpty else { return }
        offset += UInt64(data.count)
        let lines = splitter.append(data).filter { !$0.isEmpty }
        if !lines.isEmpty { onLines(lines) }
    }
}
