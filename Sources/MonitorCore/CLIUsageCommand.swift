import Foundation
import Darwin

/// Owns a new process group, never an existing Claude worker. All I/O is bounded.
final class CLIUsageCommand: @unchecked Sendable {
    private let lock = NSLock()
    private var pid: pid_t = 0
    private var cancelled = false
    private var reaped = false
    private var exitCode: Int32?
    let outputFD: Int32
    let errorFD: Int32?

    init(executable: URL, arguments: [String], environment: [String: String], directory: URL?, terminal: Bool) throws {
        var stdoutPipe: [Int32] = [0, 0], stderrPipe: [Int32] = [0, 0]
        var master: Int32 = -1, slave: Int32 = -1
        if terminal {
            var size = winsize(ws_row: 60, ws_col: 160, ws_xpixel: 0, ws_ypixel: 0)
            guard openpty(&master, &slave, nil, nil, &size) == 0 else { throw ClaudeCLIUsageError.processFailure }
            outputFD = master; errorFD = nil
        } else {
            guard pipe(&stdoutPipe) == 0 else { throw ClaudeCLIUsageError.processFailure }
            guard pipe(&stderrPipe) == 0 else { close(stdoutPipe[0]); close(stdoutPipe[1]); throw ClaudeCLIUsageError.processFailure }
            outputFD = stdoutPipe[0]; errorFD = stderrPipe[0]
        }
        let childInput = terminal ? slave : open("/dev/null", O_RDONLY)
        let childOutput = terminal ? slave : stdoutPipe[1]
        let childError = terminal ? slave : stderrPipe[1]
        defer {
            close(childInput)
            if !terminal { close(childOutput); close(childError) }
        }
        var actions: posix_spawn_file_actions_t?
        var attr: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions); posix_spawnattr_init(&attr)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attr) }
        posix_spawn_file_actions_adddup2(&actions, childInput, STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&actions, childOutput, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, childError, STDERR_FILENO)
        posix_spawn_file_actions_addclose(&actions, outputFD)
        if let errorFD { posix_spawn_file_actions_addclose(&actions, errorFD) }
        if let directory { posix_spawn_file_actions_addchdir_np(&actions, directory.path) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attr, 0)
        let args = ([executable.path] + arguments).map { strdup($0) } + [nil]
        let env = environment.sorted { $0.key < $1.key }.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { for pointer in args { free(pointer) }; for pointer in env { free(pointer) } }
        let result = args.withUnsafeBufferPointer { argv in
            env.withUnsafeBufferPointer { envp in
                posix_spawn(&pid, executable.path, &actions, &attr, argv.baseAddress!, envp.baseAddress!)
            }
        }
        guard result == 0 else {
            close(outputFD); if let errorFD { close(errorFD) }
            throw ClaudeCLIUsageError.processFailure
        }
        guard fcntl(outputFD, F_SETFL, O_NONBLOCK) != -1,
              errorFD.map({ fcntl($0, F_SETFL, O_NONBLOCK) != -1 }) ?? true else {
            stop()
            close(outputFD)
            if let errorFD { close(errorFD) }
            throw ClaudeCLIUsageError.processFailure
        }
    }
    deinit { stop(); close(outputFD); if let errorFD { close(errorFD) } }

    func readAvailable(_ fd: Int32) -> Data {
        var output = Data(), bytes = [UInt8](repeating: 0, count: 16384)
        while true {
            let count = Darwin.read(fd, &bytes, bytes.count)
            if count <= 0 { break }
            output.append(contentsOf: bytes.prefix(count))
            if output.count > 2_097_152 { break }
        }
        return output
    }
    func poll() -> Int32? {
        let result: Int32? = lock.withLock {
            if reaped { return exitCode }
            var status: Int32 = 0
            guard waitpid(pid, &status, WNOHANG) == pid else { return nil }
            // The leader is reaped, but any descendants still belong to this owned group.
            _ = kill(-pid, SIGKILL)
            reaped = true
            exitCode = (status & 0x7f) == 0 ? ((status >> 8) & 0xff) : 128 + (status & 0x7f)
            return exitCode
        }
        return result
    }
    func stop() {
        lock.withLock {
            guard !reaped, pid > 0 else { return }
            cancelled = true
            _ = kill(-pid, SIGTERM)
            // The process group is app-owned. SIGKILL ensures cancellation is bounded.
            _ = kill(-pid, SIGKILL)
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
            reaped = true; exitCode = 130
        }
    }
    var isCancelled: Bool { lock.withLock { cancelled } }

    func collect(timeout: TimeInterval, until: (@Sendable (Data) -> Bool)? = nil) async throws -> CLIUsageCommandOutput {
        try await withTaskCancellationHandler {
            try await Task.detached { [self] in
                let deadline = Date().addingTimeInterval(timeout)
                var stdout = Data(), stderr = Data()
                while true {
                    if isCancelled { throw CancellationError() }
                    stdout.append(readAvailable(outputFD))
                    if let errorFD { stderr.append(readAvailable(errorFD)) }
                    guard stdout.count + stderr.count <= 2_097_152 else { stop(); throw ClaudeCLIUsageError.outputLimit }
                    if let code = poll() {
                        stdout.append(readAvailable(outputFD)); if let errorFD { stderr.append(readAvailable(errorFD)) }
                        guard stdout.count + stderr.count <= 2_097_152 else { throw ClaudeCLIUsageError.outputLimit }
                        return CLIUsageCommandOutput(exitCode: code, stdout: stdout, stderr: stderr)
                    }
                    if let until, until(stdout) { stop(); return CLIUsageCommandOutput(exitCode: 0, stdout: stdout, stderr: stderr) }
                    guard Date() < deadline else { stop(); throw ClaudeCLIUsageError.timedOut }
                    usleep(10_000)
                }
            }.value
        } onCancel: { self.stop() }
    }
}
