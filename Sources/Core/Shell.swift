import Foundation

enum Shell {
    struct Output: Sendable { let status: Int32; let text: String }

    /// Lance un programme sans passer par un shell : aucun argument n'est interprété.
    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval? = nil) async -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return Output(status: -1, text: error.localizedDescription) }
        // Arrête un programme qui ne répond plus, au lieu de bloquer l'app.
        let watchdog = DispatchWorkItem { [pid = process.processIdentifier] in kill(pid, SIGTERM) }
        if let timeout { DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog) }
        defer { watchdog.cancel() }
        let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        return Output(status: process.terminationStatus, text: String(decoding: data, as: UTF8.self))
    }

    /// Livre la sortie ligne par ligne ; le programme est arrêté si on cesse de l'écouter.
    static func lines(_ executable: String, _ arguments: [String]) -> AsyncStream<Line> {
        AsyncStream { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            process.standardInput = FileHandle.nullDevice
            do { try process.run() } catch {
                continuation.yield(.exit(-1))
                continuation.finish()
                return
            }
            let pid = process.processIdentifier
            let reader = Task.detached {
                do {
                    for try await line in pipe.fileHandleForReading.bytes.lines { continuation.yield(.text(line)) }
                } catch {}
                process.waitUntilExit()
                continuation.yield(.exit(process.terminationStatus))
                continuation.finish()
            }
            continuation.onTermination = { reason in
                guard case .cancelled = reason else { return }
                kill(pid, SIGTERM)
                reader.cancel()
            }
        }
    }

    enum Line: Sendable { case text(String), exit(Int32) }
}
