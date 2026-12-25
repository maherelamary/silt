import Foundation

public enum Shell {
    public struct Result: Sendable {
        public let status: Int32
        public let stdout: String
        public let stderr: String

        public var ok: Bool { status == 0 }
    }

    /// How long to wait for a command, and what becomes of it after that.
    public enum Limit: Sendable {
        /// Ends it. Only for a command that just reads something.
        case stop(after: TimeInterval)
        /// Lets it carry on and only stops waiting. For anything that makes a
        /// change, because half an erase is worse than a slow one.
        case leave(after: TimeInterval)

        var seconds: TimeInterval {
            switch self {
            case .stop(let seconds), .leave(let seconds): return seconds
            }
        }
    }

    public struct TookTooLong: Error, LocalizedError {
        public let command: String
        public let limit: Limit

        public var errorDescription: String? {
            let time = limit.seconds < 120 ? "\(Int(limit.seconds)) seconds" : "\(Int(limit.seconds / 60)) minutes"
            switch limit {
            case .stop: return "\(command) did not answer within \(time)."
            case .leave:
                return "\(command) is taking longer than \(time). It was not interrupted and may still finish. "
                    + "Scan again later to see."
            }
        }
    }

    /// Collects both pipes from the reader queues.
    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var out = Data()
        private var err = Data()

        func setOut(_ data: Data) { lock.lock(); out = data; lock.unlock() }
        func setErr(_ data: Data) { lock.lock(); err = data; lock.unlock() }

        var stdoutText: String {
            lock.lock(); defer { lock.unlock() }
            return String(data: out, encoding: .utf8) ?? ""
        }
        var stderrText: String {
            lock.lock(); defer { lock.unlock() }
            return String(data: err, encoding: .utf8) ?? ""
        }
    }

    /// Runs a command and captures its output.
    ///
    /// Both pipes are drained concurrently. Reading one to the end first would
    /// only move the deadlock: a child that fills the other pipe's 64 KB
    /// buffer blocks forever and never closes the one being read.
    ///
    /// Throws `TookTooLong` when there is no complete answer in time. That
    /// covers a command that has ended but left something behind that holds on
    /// to its output, so half an answer never passes for a whole one. Nothing
    /// is ended unless the caller says that it may be.
    @discardableResult
    public static func run(
        _ executable: String, _ arguments: [String], limit: Limit = .leave(after: 60)
    ) throws -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let output = Output()
        let group = DispatchGroup()
        group.enter()
        process.terminationHandler = { _ in group.leave() }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            group.leave()
            throw error
        }

        let queue = DispatchQueue(label: "silt.shell", attributes: .concurrent)

        group.enter()
        queue.async {
            output.setOut(outPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }
        group.enter()
        queue.async {
            output.setErr(errPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }

        // This clock stands still while the Mac sleeps.
        if group.wait(timeout: .now() + limit.seconds) == .timedOut {
            if case .stop = limit { end(process, group) }
            let name = (executable as NSString).lastPathComponent
            throw TookTooLong(command: ([name] + arguments).joined(separator: " "), limit: limit)
        }

        // The number of a signal must not pass for an exit status: 1 is what
        // several tools use to say "nothing found". Shells add 128 as well.
        let status = process.terminationStatus + (process.terminationReason == .uncaughtSignal ? 128 : 0)
        return Result(status: status, stdout: output.stdoutText, stderr: output.stderrText)
    }

    /// Only ever for a command Silt started itself, never for a simulator or
    /// an emulator.
    private static func end(_ process: Process, _ group: DispatchGroup) {
        process.terminate()
        if group.wait(timeout: .now() + 2) == .timedOut, process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
    }

    /// Whether a process with exactly this name is running, for any user of
    /// this Mac. nil when pgrep could not tell, which is not the same as no.
    public static func isProcessRunning(_ name: String, pgrep: String = "/usr/bin/pgrep") -> Bool? {
        switch (try? run(pgrep, ["-x", name], limit: .stop(after: 10)))?.status {
        case 0: return true
        case 1: return false   // no match
        default: return nil
        }
    }
}
