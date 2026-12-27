import Foundation

/// Which steps a start went through, so a start that fails without Wi-Fi can be told apart afterwards.
/// Stage names and times only: no words, addresses or names.
@MainActor enum StartTrace {
    private struct Entry: Codable { let at: Date; let stage: String }
    private static let longest = 60
    private static var file: URL { URL.applicationSupportDirectory.appending(path: "Muse").appending(path: "start-trace.json") }

    static func note(_ stage: String) {
        var entries = (try? JSONDecoder().decode([Entry].self, from: Data(contentsOf: file))) ?? []
        entries.append(Entry(at: .now, stage: stage))
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(Array(entries.suffix(longest))).write(to: file, options: [.atomic, .completeFileProtection])
        } catch {
            // A missing trace must never stop a start.
        }
    }

    /// The kind of failure, as the code names it.
    static func kind(_ error: Error) -> String {
        if let issue = error as? DiscoveryIssue { return "discovery." + issue.rawValue }
        if let issue = error as? GlideReconnectError { return "reconnect.\(issue)" }
        return error is CancellationError ? "cancelled" : String(describing: type(of: error))
    }
}

extension ProbeModel {
    /// Pictures arrive a few times a second, and one can be late just after the network changed or the owner
    /// came back from Control Center. A connection is only given up when no picture comes for a while.
    func stillReady(within seconds: Double = 6) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !readyToStream, hasSession, !closing, !Task.isCancelled, ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return false }
        }
        return readyToStream
    }

    /// The parts a ready connection consists of, for the trace.
    var startState: String {
        let age = latestFrame.map { String(format: "%.1f", -$0.metadata.receivedAt.timeIntervalSinceNow) } ?? "none"
        let failure = lastFailure.map { String(String(describing: $0).prefix { $0 != "(" }) } ?? "none"
        return "session=\(hasSession) phone=\(phoneReady) touch=\(inputReady) pictureAge=\(age) route=\(localConnection.status == .connected) failure=\(failure)"
    }
}

#if DEBUG
extension ProbeModel {
    /// USB development smoke test. No assistant, sharing, microphone or input.
    func checkSavedConnection() async {
        guard UserDefaults.standard.string(forKey: "glide.lastPhone") != nil,
              UserDefaults.standard.string(forKey: PhoneSetupRecovery.key) != PhoneSetupRecovery.pairAgain.rawValue
        else { StartTrace.note("connection check requires setup"); return }
        for _ in 0..<40 where !CellularStartup.isFrontmost {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
        checksChatGPT = false
        let path = await CellularStartup.Path.sample()
        guard CellularStartup.isFrontmost, !Task.isCancelled else {
            StartTrace.note("connection check not in foreground")
            return
        }
        StartTrace.note("connection check on " + path.name)
        let checkPath = ProcessInfo.processInfo.arguments.contains("--check-chatgpt-path")
        if checkPath {
            let result = await ChatGPTReachability.check()
            StartTrace.note("connection check before path \(path.name) chatgpt \(result.rawValue)")
            guard CellularStartup.isFrontmost, !Task.isCancelled else { return }
        }
        do {
            try await restorePhone()
            StartTrace.note("connection check ready " + startState)
        } catch {
            StartTrace.note("connection check failed " + StartTrace.kind(error) + " " + startState)
        }
        if checkPath, !Task.isCancelled {
            let current = await CellularStartup.Path.sample()
            let result = await ChatGPTReachability.check()
            StartTrace.note("connection check after path \(current.name) chatgpt \(result.rawValue)")
        }
        if !closing { await stop() }
    }
}
#endif
