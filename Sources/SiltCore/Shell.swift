import Foundation

public enum Shell {
    public struct Result: Sendable {
        public let status: Int32
        public let stdout: String
        public let stderr: String

        public var ok: Bool { status == 0 }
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
    @discardableResult
    public static func run(_ executable: String, _ arguments: [String]) throws -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        try process.run()

        let output = Output()
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "reclaim.shell", attributes: .concurrent)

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

        process.waitUntilExit()
        group.wait()

        return Result(status: process.terminationStatus, stdout: output.stdoutText, stderr: output.stderrText)
    }

    /// True when a process with exactly this name is running.
    public static func isProcessRunning(_ name: String) -> Bool {
        guard let result = try? run("/usr/bin/pgrep", ["-x", name]) else { return false }
        return result.ok && !result.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Three-way answer for "is anything matching this command line alive?".
    /// `nil` means pgrep itself could not answer, which must never be read as
    /// "nothing is running".
    public static func processMatchingCommandLine(_ pattern: String) -> Bool? {
        guard let result = try? run("/usr/bin/pgrep", ["-f", pattern]) else { return nil }
        switch result.status {
        case 0: return true
        case 1: return false   // pgrep found no match
        default: return nil    // pgrep errored
        }
    }
}
