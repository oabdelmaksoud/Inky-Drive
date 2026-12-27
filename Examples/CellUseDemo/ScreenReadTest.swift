import DeviceHubFFI
import MuseLink
import SwiftUI
import UIKit

/// Measures how long the phone's own accessibility information takes to read, and how much it holds beyond text:
/// buttons, buttons without a text, switches and fields. Only counts and durations are kept, never what the screen says.
@MainActor @Observable
final class ScreenReadTest {
    static let shared = ScreenReadTest()

    struct Read: Codable, Equatable {
        let background: Bool
        let seconds: Double
        let elements: Int, named: Int, buttons: Int, unnamedButtons: Int, switches: Int, switchesWithState: Int, fields: Int
        /// With a place on the screen, and not on the screen at all.
        let placed: Int, hidden: Int
        /// "whole", or why the read stopped early.
        let end: String
    }

    struct Report: Codable, Equatable {
        var reads: [Read] = []
        var end = ""
    }

    static let total = 12
    private static let pause = Duration.seconds(4)
    private static let patience = Duration.seconds(8)
    private static let ends = ["whole", "ran out of time", "too many elements", "too deep", "partly unreadable", "failed"]

    private(set) var report = Report()
    private(set) var isRunning = false
    /// The last screen read. It stays in memory on this phone and is never saved.
    private(set) var latest: ScreenReading?
    @ObservationIgnored private var work: Task<Void, Never>?

    /// `isLive` tells whether a session is still running: the read happens on its connection to the phone.
    func start(isLive: @escaping @MainActor () -> Bool) {
        guard !isRunning else { return }
        isRunning = true
        report = Report()
        work = Task { [weak self] in
            await self?.run(isLive)
            guard let self else { return }
            isRunning = false
            save()
            AssistantReplies.muse.notifyStatus("The screen reading test is finished. Open Inky to see the result.")
        }
    }

    func cancel() { work?.cancel() }

    private func run(_ isLive: @MainActor () -> Bool) async {
        // However the test ends, no request is left behind for a later session.
        defer { ScreenReader.cancel() }
        for _ in 0..<Self.total {
            guard isLive() else { report.end = "The session ended before the test was finished."; return }
            guard let read = await read() else {
                report.end = Task.isCancelled ? "Stopped." : "The phone didn’t answer a read in 8 seconds."
                return
            }
            report.reads.append(read)
            save()
            do { try await Task.sleep(for: Self.pause) } catch { break }
        }
        report.end = Task.isCancelled ? "Stopped." : "Finished."
    }

    private func read() async -> Read? {
        let wasBehind = UIApplication.shared.applicationState == .background
        guard let reading = await ScreenReader.read(within: Self.patience) else { return nil }
        latest = reading
        let isBehind = wasBehind && UIApplication.shared.applicationState == .background
        let shown = reading.elements.filter(\.isVisible), buttons = shown.filter { $0.kind == .button }, toggles = shown.filter { $0.kind == .toggle }
        return Read(background: isBehind, seconds: reading.seconds, elements: reading.elements.count, named: shown.filter { !$0.name.isEmpty }.count,
                    buttons: buttons.count, unnamedButtons: buttons.filter(\.name.isEmpty).count, switches: toggles.count,
                    switchesWithState: toggles.filter { $0.isOn != nil }.count, fields: shown.filter { $0.kind == .field }.count,
                    placed: shown.filter { $0.frame != nil }.count, hidden: reading.elements.count - shown.count,
                    end: Self.ends[min(reading.end.rawValue, Self.ends.count - 1)])
    }

    private func save() {
        let folder = URL.applicationSupportDirectory.appending(path: "Muse")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(report).write(to: folder.appending(path: "screen-read-test.json"),
                                                   options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch { print("Inky could not save the screen reading test.") }
    }
}

struct ScreenReadTestView: View {
    let live: MuseLive
    @State private var test = ScreenReadTest.shared

    var body: some View {
        Form {
            Section {
                if test.isRunning {
                    ProgressView(value: Double(test.report.reads.count), total: Double(ScreenReadTest.total)) {
                        Text("\(test.report.reads.count) of \(ScreenReadTest.total) reads")
                    }
                    Text("Now open a few other apps, one after another, until the notification comes.").font(.headline)
                    Button("Stop the test", role: .destructive) { test.cancel() }
                } else {
                    Button("Start the test") {
                        live.isPaused = true
                        test.start { [weak live] in live?.phase == .live }
                    }
                    .disabled(live.phase != .live).accessibilityIdentifier("screenread.start")
                    if live.phase != .live { Text("Start sharing first, then come back here.") }
                }
            } footer: {
                Text("This reads the buttons, switches and fields of whatever app is in front, 12 times in about a minute, to see how long it takes. It pauses the assistant, touches nothing, and keeps only counts and times, never what your screen says.")
            }
            if !test.isRunning, !test.report.reads.isEmpty { results }
        }
        .settingsBackground()
        .navigationTitle("Screen reading").navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private var results: some View {
        let reads = test.report.reads, whole = reads.filter { $0.end == "whole" }
        Section {
            LabeledContent("Whole screens read", value: "\(whole.count) of \(reads.count)")
            LabeledContent("Behind another app", value: "\(reads.filter(\.background).count) of \(reads.count)")
            LabeledContent("Average time", value: String(format: "%.2f s", reads.map(\.seconds).reduce(0, +) / Double(reads.count)))
            LabeledContent("Slowest", value: String(format: "%.2f s", reads.map(\.seconds).max() ?? 0))
            LabeledContent("Buttons without a text", value: "\(reads.map(\.unnamedButtons).reduce(0, +)) of \(reads.map(\.buttons).reduce(0, +))")
            LabeledContent("Switches, with on or off known", value: "\(reads.map(\.switchesWithState).reduce(0, +)) of \(reads.map(\.switches).reduce(0, +))")
            LabeledContent("With a place on the screen", value: "\(reads.map(\.placed).reduce(0, +)) of \(reads.map { $0.elements - $0.hidden }.reduce(0, +))")
        } header: {
            Text("Result")
        } footer: {
            Text(test.report.end)
        }
        if let latest = test.latest {
            Section {
                ForEach(Array(latest.elements.filter { $0.isVisible && !$0.name.isEmpty && $0.kind != .other }.prefix(60).enumerated()), id: \.offset) { _, element in
                    LabeledContent(element.name, value: element.kind.rawValue + (element.isOn.map { $0 ? ", on" : ", off" } ?? ""))
                }
            } header: {
                Text("The last screen, as Inky sees it")
            } footer: {
                Text("Shown here only. It isn’t saved or sent anywhere.")
            }
        }
        Section("Each read") {
            ForEach(Array(reads.enumerated()), id: \.offset) { _, read in
                LabeledContent("\(read.elements) elements, \(read.buttons) buttons", value: String(format: "%.2f s", read.seconds) + (read.end == "whole" ? "" : ", " + read.end))
            }
        }
    }
}

/// Asks the phone connection for the front app's elements. A session must be running: the read happens on its connection.
@MainActor
enum ScreenReader {
    static func read(within patience: Duration) async -> ScreenReading? {
        let request = skyphone_ax_screen_request()
        guard request != 0 else { return nil }
        let deadline = ContinuousClock.now + patience
        while ContinuousClock.now < deadline, !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(40)) } catch { break }
            var serial: UInt32 = 0
            let length = skyphone_ax_screen_copy(nil, 0, &serial)
            // Only the answer to this very request counts: an older read shows an older page.
            guard serial == request else { continue }
            var bytes = [UInt8](repeating: 0, count: length)
            guard skyphone_ax_screen_copy(&bytes, length, &serial) == length, serial == request else { continue }
            skyphone_ax_screen_cancel()
            return ScreenReading(String(decoding: bytes, as: UTF8.self))
        }
        skyphone_ax_screen_cancel()
        return nil
    }

    static func cancel() { skyphone_ax_screen_cancel() }
}
