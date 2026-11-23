import Foundation

/// A launched child process that can be stopped from any task.
public final class RunningProcess: @unchecked Sendable {
    private let process: Process
    private let lock = NSLock()
    private var exitStatus: Int32?
    private var waiters: [CheckedContinuation<Int32, Never>] = []

    init(process: Process) {
        self.process = process
    }

    /// Sends SIGTERM.
    public func terminate() {
        lock.lock()
        let running = exitStatus == nil
        lock.unlock()
        if running, process.isRunning { process.terminate() }
    }

    fileprivate func didExit(_ status: Int32) {
        lock.lock()
        exitStatus = status
        let pending = waiters
        waiters = []
        lock.unlock()
        for waiter in pending { waiter.resume(returning: status) }
    }

    /// Waits for the process to exit and returns its status.
    public func waitForExit() async -> Int32 {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let exitStatus {
                lock.unlock()
                continuation.resume(returning: exitStatus)
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
        }
    }
}

public enum ProcessRunner {
    public struct Output: Sendable {
        public var status: Int32
        public var stdout: String
        public var stderr: String
    }

    /// Launches a process with stdin closed and stdout/stderr piped.
    static func launch(_ executable: String, _ arguments: [String], env: [String: String]?,
                       cwd: URL?) throws -> (RunningProcess, FileHandle, FileHandle) {
        let (process, out, err, _) = try launch(executable, arguments, env: env, cwd: cwd, openStdin: false)
        return (process, out, err)
    }

    /// Launches a process with stdout/stderr piped. With `openStdin`, the returned handle writes to the
    /// process's stdin (used to paste sign-in codes); otherwise stdin is /dev/null, which Codex needs.
    static func launch(_ executable: String, _ arguments: [String], env: [String: String]?, cwd: URL?,
                       openStdin: Bool) throws -> (RunningProcess, FileHandle, FileHandle, FileHandle?) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let env { process.environment = env }
        if let cwd { process.currentDirectoryURL = cwd }
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        var input: Pipe?
        if openStdin {
            let pipe = Pipe()
            process.standardInput = pipe
            input = pipe
        } else {
            process.standardInput = FileHandle.nullDevice
        }
        let handle = RunningProcess(process: process)
        process.terminationHandler = { [handle] p in handle.didExit(p.terminationStatus) }
        try process.run()
        return (handle, out.fileHandleForReading, err.fileHandleForReading, input?.fileHandleForWriting)
    }

    /// Runs a short command and collects its output. The process is terminated after `timeout` seconds.
    public static func capture(_ executable: String, _ arguments: [String], env: [String: String]? = nil,
                               cwd: URL? = nil, timeout: TimeInterval = 10) async throws -> Output {
        let (proc, out, err) = try launch(executable, arguments, env: env, cwd: cwd)
        let timer = Task {
            try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            proc.terminate()
        }
        async let stdoutData = readAll(out)
        async let stderrData = readAll(err)
        let (o, e) = await (stdoutData, stderrData)
        let status = await proc.waitForExit()
        timer.cancel()
        return Output(status: status, stdout: String(decoding: o, as: UTF8.self),
                      stderr: String(decoding: e, as: UTF8.self))
    }

    /// Lines from a pipe as soon as they are written. (`FileHandle.bytes` can hold data back until
    /// its buffer fills, which would stall live streaming.)
    public static func lines(_ handle: FileHandle) -> AsyncStream<String> {
        AsyncStream { continuation in
            let buffer = LineBuffer()
            handle.readabilityHandler = { h in
                let data = h.availableData
                if data.isEmpty {
                    h.readabilityHandler = nil
                    if let rest = buffer.finish() { continuation.yield(rest) }
                    continuation.finish()
                    return
                }
                for line in buffer.append(data) { continuation.yield(line) }
            }
            continuation.onTermination = { _ in handle.readabilityHandler = nil }
        }
    }

    static func readAll(_ handle: FileHandle) async -> Data {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let data = handle.readDataToEndOfFile()
                continuation.resume(returning: data)
            }
        }
    }
}

/// Splits a byte stream into UTF-8 lines.
final class LineBuffer: @unchecked Sendable {
    private var data = Data()
    private let lock = NSLock()

    func append(_ chunk: Data) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        data.append(chunk)
        var lines: [String] = []
        while let index = data.firstIndex(of: 0x0A) {
            var lineData = data[data.startIndex..<index]
            if lineData.last == 0x0D { lineData = lineData.dropLast() }
            lines.append(String(decoding: lineData, as: UTF8.self))
            data.removeSubrange(data.startIndex...index)
        }
        return lines
    }

    /// The unfinished line, left in the buffer.
    func pending() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return data.isEmpty ? nil : String(decoding: data, as: UTF8.self)
    }

    func finish() -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard !data.isEmpty else { return nil }
        let rest = String(decoding: data, as: UTF8.self)
        data = Data()
        return rest
    }
}

/// Lines from a pipe, read one at a time with `next()`. Unlike `ProcessRunner.lines`, a reader can stop
/// and hand the rest to another task without losing lines (Claude's `prompt_suggestion` after `result`).
/// One reader at a time.
final class LineSource: @unchecked Sendable {
    private let lock = NSLock()
    private let buffer = LineBuffer()
    private var pending: [String] = []
    private var finished = false
    private var waiter: CheckedContinuation<String?, Never>?

    init(_ handle: FileHandle) {
        handle.readabilityHandler = { [self] h in
            let data = h.availableData
            if data.isEmpty {
                h.readabilityHandler = nil
                push(buffer.finish().map { [$0] } ?? [], finish: true)
            } else {
                push(buffer.append(data), finish: false)
            }
        }
    }

    private func push(_ lines: [String], finish: Bool) {
        lock.lock()
        pending.append(contentsOf: lines)
        if finish { finished = true }
        var resume: (CheckedContinuation<String?, Never>, String?)?
        if let waiter {
            if !pending.isEmpty {
                resume = (waiter, pending.removeFirst())
                self.waiter = nil
            } else if finished {
                resume = (waiter, nil)
                self.waiter = nil
            }
        }
        lock.unlock()
        if let (waiter, line) = resume { waiter.resume(returning: line) }
    }

    /// The next line, or nil once the pipe is closed and every line was read.
    func next() async -> String? {
        await withCheckedContinuation { continuation in
            lock.lock()
            if !pending.isEmpty {
                let line = pending.removeFirst()
                lock.unlock()
                continuation.resume(returning: line)
            } else if finished {
                lock.unlock()
                continuation.resume(returning: nil)
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }
}
