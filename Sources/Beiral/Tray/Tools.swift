import Foundation

/// Command-line tools already on the Mac. Beiral installs nothing.
enum Tools {
    /// An app launched from Finder does not inherit the terminal's PATH.
    nonisolated static let directories = ["/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/.local/bin"]

    nonisolated static func find(_ name: String, in directories: [String] = Tools.directories) -> URL? {
        directories.lazy.map { "\($0)/\(name)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    /// Runs and waits off the main thread. `started` provides the running process to callers that need to interrupt it.
    nonisolated static func run(_ tool: URL, _ arguments: [String], failure: String,
                                started: (@Sendable (Process) -> Void)? = nil) async throws {
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
                started?(process)
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
        guard status == 0 else { throw FileConverter.Failure.failed(failure) }
    }
}
