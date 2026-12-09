import Darwin
import Foundation

enum Terminal {
    enum InputError: LocalizedError {
        case unavailable
        case endOfInput
        case interrupted
        case tooLong
        case invalidInput

        var errorDescription: String? {
            switch self {
            case .unavailable: "Open the CLI in a terminal and try again."
            case .endOfInput: "Terminal input ended."
            case .interrupted: "Input canceled."
            case .tooLong: "The input is too long."
            case .invalidInput: "The input contains invalid characters."
            }
        }
    }

    private struct TerminalSignal: Error {
        let number: Int32
    }

    private static let inputQueue = DispatchQueue(label: "password-repair.terminal")

    static var isInteractive: Bool {
        isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1
            && tcgetpgrp(STDIN_FILENO) == getpgrp()
    }

    static func write(_ message: String) {
        try? FileHandle.standardOutput.write(contentsOf: Data((message + "\n").utf8))
    }

    static func error(_ message: String) {
        try? FileHandle.standardError.write(contentsOf: Data((message + "\n").utf8))
    }

    static func read(_ prompt: String) async throws -> String {
        try await read(prompt, secret: false)
    }

    static func readSecret(_ prompt: String) async throws -> String {
        try await read(prompt, secret: true)
    }

    private static func read(_ prompt: String, secret: Bool) async throws -> String {
        try Task.checkCancellation()
        let input: String = try await withCheckedThrowingContinuation { continuation in
            inputQueue.async {
                continuation.resume(with: Result { try readLine(prompt, secret: secret) })
            }
        }
        try Task.checkCancellation()
        return input
    }

    private static func readLine(_ prompt: String, secret: Bool) throws -> String {
        guard isInteractive else { throw InputError.unavailable }
        var original = termios()
        guard tcgetattr(STDIN_FILENO, &original) == 0,
            original.c_lflag & tcflag_t(ICANON) != 0
        else { throw InputError.unavailable }
        guard secret else { return try receiveLine(prompt) }

        var hidden = original
        // Read each byte so a long paste cannot fill the terminal line buffer.
        let disabledFlags = tcflag_t(ICANON | ECHO | ECHONL | ISIG | IEXTEN)
        hidden.c_lflag &= ~disabledFlags
        hidden.c_iflag &= ~tcflag_t(IXON | IXOFF | ICRNL | INLCR | IGNCR)
        let controls = withUnsafeMutableBytes(of: &hidden.c_cc) { bytes in
            let controls = Array(bytes)
            bytes[Int(VMIN)] = 1
            bytes[Int(VTIME)] = 0
            return controls
        }

        let events = kqueue()
        guard events >= 0 else { throw InputError.unavailable }
        defer { close(events) }
        var changes = [
            kevent(
                ident: UInt(STDIN_FILENO), filter: Int16(EVFILT_READ),
                flags: UInt16(EV_ADD), fflags: 0, data: 0, udata: nil)
        ]
        var dispositions: [(number: Int32, original: sigaction)] = []
        for number in [SIGTERM, SIGHUP, SIGINT, SIGQUIT] {
            var action = sigaction()
            guard sigaction(number, nil, &action) == 0 else { throw InputError.unavailable }
            guard action.__sigaction_u.__sa_handler == nil else { continue }
            dispositions.append((number, action))
            changes.append(
                kevent(
                    ident: UInt(number), filter: Int16(EVFILT_SIGNAL),
                    flags: UInt16(EV_ADD), fflags: 0, data: 0, udata: nil))
        }
        guard kevent(events, changes, Int32(changes.count), nil, 0, nil) == 0 else {
            throw InputError.unavailable
        }

        var current = termios()
        let result = Result {
            // Read default termination signals from the same queue as input.
            var ignore = sigaction()
            ignore.__sigaction_u.__sa_handler = SIG_IGN
            for (number, _) in dispositions {
                guard sigaction(number, &ignore, nil) == 0 else { throw InputError.unavailable }
            }
            guard tcsetattr(STDIN_FILENO, TCSAFLUSH, &hidden) == 0,
                tcgetattr(STDIN_FILENO, &current) == 0, current.c_lflag & disabledFlags == 0
            else { throw InputError.unavailable }
            try showPrompt(prompt)
            return try receiveSecret(controls, events: events)
        }
        var restored: Int32
        repeat {
            restored = tcsetattr(STDIN_FILENO, TCSAFLUSH, &original)
        } while restored == -1 && errno == EINTR
        for (number, var action) in dispositions {
            _ = sigaction(number, &action, nil)
        }

        if case .failure(let signal as TerminalSignal) = result { terminate(signal.number) }
        var pending: [kevent] = Array(repeating: kevent(), count: changes.count)
        var noWait = timespec()
        let count = kevent(events, nil, 0, &pending, Int32(pending.count), &noWait)
        if let signal = pending.prefix(max(0, Int(count))).first(where: {
            $0.filter == Int16(EVFILT_SIGNAL)
        }) {
            terminate(Int32(signal.ident))
        }
        write("")
        guard restored == 0 else { throw InputError.unavailable }
        return try result.get()
    }

    private static func terminate(_ number: Int32) -> Never {
        var mask = sigset_t()
        sigemptyset(&mask)
        sigaddset(&mask, number)
        pthread_sigmask(SIG_UNBLOCK, &mask, nil)
        if kill(getpid(), number) == 0 { pause() }
        _exit(128 + number)
    }

    private static func showPrompt(_ prompt: String) throws {
        do {
            try FileHandle.standardOutput.write(contentsOf: Data(prompt.utf8))
        } catch {
            throw InputError.unavailable
        }
    }

    private static func receiveSecret(_ controls: [UInt8], events: Int32) throws -> String {
        var bytes = [UInt8](repeating: 0, count: Int(MAX_CANON))
        var byte: UInt8 = 0
        var length = 0
        var tooLong = false
        defer {
            _ = bytes.withUnsafeMutableBytes { memset_s($0.baseAddress, $0.count, 0, $0.count) }
            _ = memset_s(&byte, 1, 0, 1)
        }
        while true {
            var event = kevent()
            let ready = kevent(events, nil, 0, &event, 1, nil)
            guard ready == 1 else {
                throw errno == EINTR ? InputError.interrupted : InputError.unavailable
            }
            if event.filter == Int16(EVFILT_SIGNAL) {
                throw TerminalSignal(number: Int32(event.ident))
            }
            let count = Darwin.read(STDIN_FILENO, &byte, 1)
            guard count >= 0 else {
                throw errno == EINTR ? InputError.interrupted : InputError.unavailable
            }
            guard count == 1 else { throw InputError.endOfInput }

            switch byte {
            case 10, 13:
                guard !tooLong else { throw InputError.tooLong }
                return try decode(bytes.prefix(length))
            case controls[Int(VINTR)], controls[Int(VQUIT)], controls[Int(VSUSP)]:
                throw InputError.interrupted
            case controls[Int(VEOF)]:
                throw InputError.endOfInput
            case controls[Int(VERASE)], 8, 127:
                if length > 0 {
                    repeat { length -= 1 } while length > 0 && bytes[length] & 0xc0 == 0x80
                }
            case controls[Int(VKILL)]:
                length = 0
            default:
                if length < bytes.count {
                    bytes[length] = byte
                    length += 1
                } else {
                    tooLong = true
                }
            }
        }
    }

    private static func receiveLine(_ prompt: String) throws -> String {
        try showPrompt(prompt)
        var bytes = [UInt8](repeating: 0, count: Int(MAX_CANON))
        let count = bytes.withUnsafeMutableBytes {
            Darwin.read(STDIN_FILENO, $0.baseAddress, $0.count)
        }
        guard count >= 0 else {
            throw errno == EINTR ? InputError.interrupted : InputError.unavailable
        }
        guard count > 0 else { throw InputError.endOfInput }
        guard count < bytes.count else { throw InputError.tooLong }
        guard bytes[count - 1] == 10 else { throw InputError.endOfInput }
        return try decode(bytes.prefix(count - 1))
    }

    private static func decode(_ input: ArraySlice<UInt8>) throws -> String {
        guard !input.contains(0), let line = String(bytes: input, encoding: .utf8) else {
            throw InputError.invalidInput
        }
        return line
    }
}
