import Darwin
import Foundation
import Synchronization

final class CancelFlag: Sendable {
    private let state = Mutex(false)

    func set() { state.withLock { $0 = true } }

    var isSet: Bool { state.withLock { $0 } }
}

enum Monotonic {
    static func now() -> TimeInterval { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9 }
}

struct ChildProcess {
    let pid: pid_t
    let input: Int32
    let output: Int32
    let errors: Int32?

    static func spawn(_ executable: String, arguments: [String], environment: [String: String],
                      directory: String, mergingErrors: Bool = false, takesInput: Bool = true,
                      capturingErrors: Bool = false) throws -> ChildProcess {
        var stdinPipe: [Int32] = [-1, -1], stdoutPipe: [Int32] = [-1, -1], stderrPipe: [Int32] = [-1, -1]
        guard pipe(&stdinPipe) == 0 else { throw AppServerError.launchFailed(String(cString: strerror(errno))) }
        guard pipe(&stdoutPipe) == 0 else {
            close(stdinPipe[0])
            close(stdinPipe[1])
            throw AppServerError.launchFailed(String(cString: strerror(errno)))
        }
        if capturingErrors, pipe(&stderrPipe) != 0 {
            for fd in stdinPipe + stdoutPipe { close(fd) }
            throw AppServerError.launchFailed(String(cString: strerror(errno)))
        }
        for fd in stdinPipe + stdoutPipe + stderrPipe where fd >= 0 { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        if takesInput {
            posix_spawn_file_actions_adddup2(&actions, stdinPipe[0], STDIN_FILENO)
        } else {
            posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        }
        posix_spawn_file_actions_adddup2(&actions, stdoutPipe[1], STDOUT_FILENO)
        if capturingErrors {
            posix_spawn_file_actions_adddup2(&actions, stderrPipe[1], STDERR_FILENO)
        } else if mergingErrors {
            posix_spawn_file_actions_adddup2(&actions, stdoutPipe[1], STDERR_FILENO)
        } else {
            posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        }
        posix_spawn_file_actions_addchdir_np(&actions, directory)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Own process group so cleanup reaches wrappers' children; CLOEXEC_DEFAULT keeps the history lock out of the child.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
                                                    | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attributes, 0)
        var noSignals = sigset_t(), allSignals = sigset_t()
        sigemptyset(&noSignals)
        sigfillset(&allSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        posix_spawnattr_setsigdefault(&attributes, &allSignals)

        let argv = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        let status = posix_spawn(&pid, executable, &actions, &attributes, argv, envp)
        close(stdinPipe[0])
        close(stdoutPipe[1])
        if capturingErrors { close(stderrPipe[1]) }
        guard status == 0 else {
            close(stdinPipe[1])
            close(stdoutPipe[0])
            if capturingErrors { close(stderrPipe[0]) }
            throw AppServerError.launchFailed(String(cString: strerror(status)))
        }
        for fd in [stdinPipe[1], stdoutPipe[0]] + (capturingErrors ? [stderrPipe[0]] : []) {
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        }
        _ = fcntl(stdinPipe[1], F_SETNOSIGPIPE, 1)
        return ChildProcess(pid: pid, input: stdinPipe[1], output: stdoutPipe[0], errors: capturingErrors ? stderrPipe[0] : nil)
    }

    // WNOWAIT leaves the child unreaped, so its pid (and process group id) cannot be reused before finish().
    func hasExited() -> Bool {
        var info = siginfo_t()
        let status = waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT)
        return status == 0 ? info.si_pid == pid : errno == ECHILD
    }

    func finish() {
        close(input)
        close(output)
        if let errors { close(errors) }
        if !hasExited() {
            kill(-pid, SIGTERM)
            for _ in 0..<20 where !hasExited() { usleep(50_000) }
        }
        kill(-pid, SIGKILL)
        var status: Int32 = 0
        for _ in 0..<40 {
            if waitpid(pid, &status, WNOHANG) == pid { return }
            usleep(50_000)
        }
        let pid = pid
        DispatchQueue.global(qos: .utility).async {
            var status: Int32 = 0
            _ = waitpid(pid, &status, 0)
        }
    }
}

struct LineSession {
    let child: ChildProcess
    let deadline: TimeInterval
    let cancel: CancelFlag
    var buffer = Data()
    var errorBuffer = Data()

    init(child: ChildProcess, timeout: TimeInterval, cancel: CancelFlag) {
        self.child = child
        deadline = Monotonic.now() + timeout
        self.cancel = cancel
    }

    func slice() throws -> Int32 {
        if cancel.isSet { throw AppServerError.cancelled }
        let left = deadline - Monotonic.now()
        guard left > 0 else { throw AppServerError.timedOut }
        return Int32(min(left, 0.2) * 1_000) + 1
    }

    // With a permit, the line must fit in PIPE_BUF: a non-blocking pipe write of it is then all or nothing.
    func write(_ data: Data, permit: SendPermit? = nil) throws {
        if permit != nil, data.count > Int(PIPE_BUF) { throw AppServerError.malformed("request too large to send atomically") }
        var offset = 0
        while offset < data.count {
            let wait = try slice()
            var written = 0
            var failure: Int32 = 0
            let attempt = {
                written = data.withUnsafeBytes { Darwin.write(child.input, $0.baseAddress! + offset, data.count - offset) }
                failure = written < 0 ? errno : 0
            }
            if let permit { try permit.whileAllowed(attempt) } else { attempt() }
            if written > 0 {
                offset += written
                continue
            }
            guard written < 0, failure == EAGAIN || failure == EINTR else { throw AppServerError.closed }
            var ready = pollfd(fd: child.input, events: Int16(POLLOUT), revents: 0)
            _ = poll(&ready, 1, wait)
        }
    }

    /// Reads stdout until the child closes it, for one-shot commands that print a single reply.
    mutating func readToEnd(limit: Int = 4 << 20) throws -> Data {
        var chunk = [UInt8](repeating: 0, count: 65_536)
        var openStreams = [child.output] + (child.errors.map { [$0] } ?? [])
        while !openStreams.isEmpty {
            var ready = openStreams.map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
            let count = poll(&ready, nfds_t(ready.count), try slice())
            if count == 0 { continue }
            if count < 0 {
                if errno == EINTR { continue }
                throw AppServerError.closed
            }
            for stream in ready where stream.revents != 0 {
                let n = read(stream.fd, &chunk, chunk.count)
                if n > 0 {
                    if stream.fd == child.output { buffer.append(contentsOf: chunk[0..<n]) }
                    else { errorBuffer.append(contentsOf: chunk[0..<n]) }
                    if buffer.count + errorBuffer.count > limit { throw CLIRunner.Failure.outputTooLarge }
                } else if n == 0 {
                    openStreams.removeAll { $0 == stream.fd }
                } else if errno != EAGAIN && errno != EINTR {
                    throw AppServerError.closed
                }
            }
        }
        return buffer
    }

    // Inspect the exit status without reaping so finish() can still clean up the process group.
    func requireSuccessfulExit() throws {
        while true {
            var info = siginfo_t()
            let result = waitid(P_PID, id_t(child.pid), &info, WEXITED | WNOHANG | WNOWAIT)
            if result == 0, info.si_pid == child.pid {
                guard info.si_code == CLD_EXITED, info.si_status == 0 else {
                    throw CLIRunner.Failure.exit(info.si_code == CLD_EXITED ? info.si_status : 128 + info.si_status)
                }
                return
            }
            if result != 0, errno != EINTR { throw AppServerError.closed }
            _ = poll(nil, 0, min(try slice(), 20))
        }
    }

    mutating func response(id: Int) throws -> Data {
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<newline])
                buffer.removeSubrange(buffer.startIndex...newline)
                if let result = try AppServerWire.response(id: id, in: line) { return result }
            }
            var ready = pollfd(fd: child.output, events: Int16(POLLIN), revents: 0)
            let count = poll(&ready, 1, try slice())
            if count == 0 {
                guard child.hasExited() else { continue }
                var last = pollfd(fd: child.output, events: Int16(POLLIN), revents: 0)
                if poll(&last, 1, 0) > 0 && last.revents & Int16(POLLIN) != 0 { continue }
                throw AppServerError.closed
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw AppServerError.closed
            }
            let n = read(child.output, &chunk, chunk.count)
            if n > 0 {
                buffer.append(contentsOf: chunk[0..<n])
                if buffer.count > 8 << 20 { throw AppServerError.malformed("reply too large") }
            } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
                throw AppServerError.closed
            }
        }
    }
}
