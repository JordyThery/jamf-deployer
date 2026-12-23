import Foundation

/// Runs `/usr/bin/git` once, through the doorway. The one place the app's git
/// launches are wired up: the store, catalog checkouts, the exported
/// repository and credential lookups all use it.
///
/// Input is written on its own thread while the output is read, so neither
/// side can block the other on a full pipe, and a git that exits before it
/// has read everything can't raise SIGPIPE in the app.
nonisolated enum GitCommand {
    struct Output: Sendable {
        var status: Int32
        /// Standard output only: what callers parse. Git prints warnings
        /// (a redirected URL, an SSH server's banner) on standard error, and
        /// they must never read as an answer such as "this branch exists".
        var data: Data
        /// Standard error, empty when it was discarded.
        var errors = Data()

        var text: String { String(decoding: data, as: UTF8.self) }

        /// Both streams, for error messages: git explains some failures on
        /// standard output (a merge conflict) and most on standard error.
        var message: String {
            [text, String(decoding: errors, as: UTF8.self)]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
        }
    }

    static let executableURL = URL(filePath: "/usr/bin/git")

    /// Blocks until git exits; call it off the main actor.
    /// - Parameters:
    ///   - discardsErrors: standard error goes nowhere instead of into `errors`.
    static func run(
        _ arguments: [String],
        in directory: URL?,
        input: Data? = nil,
        discardsErrors: Bool = false,
        extraEnvironment: [String: String] = [:],
        tools: ToolDoorway
    ) throws -> Output {
        var environment = ProcessInfo.processInfo.environment.merging(extraEnvironment) { $1 }
        environment["GIT_TERMINAL_PROMPT"] = "0" // never hang on auth prompts
        let process = try tools.process(.git, executable: executableURL, arguments: arguments,
                                        directory: directory, environment: environment)
        return try run(process, input: input, discardsErrors: discardsErrors)
    }

    /// Runs a prepared process with the same pipe handling; tests use it with
    /// other executables.
    static func run(_ process: Process, input: Data?, discardsErrors: Bool = false) throws -> Output {
        let stdin = Pipe()
        let output = Pipe()
        let errorOutput = Pipe()
        process.standardInput = input == nil ? FileHandle.nullDevice : stdin
        process.standardOutput = output
        process.standardError = discardsErrors ? FileHandle.nullDevice : errorOutput
        // A child that exits before reading all of its input must not raise
        // SIGPIPE here; the write then fails and the exit status says why.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()

        let writer = stdin.fileHandleForWriting
        let written = DispatchGroup()
        if let input {
            written.enter()
            Thread.detachNewThread {
                try? writer.write(contentsOf: input)
                try? writer.close()
                written.leave()
            }
        }
        // Standard error is read on its own thread too, so a child that
        // fills one pipe while the app waits on the other can't stall.
        let errorReader = errorOutput.fileHandleForReading
        let errorsRead = DispatchGroup()
        let errors = ErrorBuffer()
        if !discardsErrors {
            errorsRead.enter()
            Thread.detachNewThread {
                errors.data = errorReader.readDataToEndOfFile()
                errorsRead.leave()
            }
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        written.wait()
        errorsRead.wait()
        process.waitUntilExit()
        return Output(status: process.terminationStatus, data: data, errors: errors.data)
    }
}

/// Standard error as read on its own thread; read back only after that
/// thread has signalled it's done.
private nonisolated final class ErrorBuffer: @unchecked Sendable {
    var data = Data()
}
