import FoundationModels
import SwiftUI
import UIKit

/// Finds out whether Apple's on-device model could control the phone: whether it still answers while another app is
/// open, how fast it is, and whether it picks the right next step. It uses made-up screens and touches nothing.
@MainActor @Observable
final class AppleTest {
    static let shared = AppleTest()

    @Generable
    struct Step {
        @Guide(description: "What to do next", .anyOf(["open", "tap", "home", "done"]))
        var action: String
        @Guide(description: "The app's name for open, the exact text to tap for tap, otherwise empty")
        var target: String
    }

    struct Answer: Codable, Equatable {
        let background: Bool
        let seconds: Double
        let result: String
        let isRight: Bool
    }

    struct Report: Codable, Equatable {
        var answers: [Answer] = []
        var seesPictures = false
        var contextSize = 0
        var isCharging = false
        var end = ""
        var behind: [Answer] { answers.filter(\.background) }
    }

    private struct Case {
        let screen: String, request: String, action: String, target: String
    }

    static let total = 20
    private static let patience = Duration.seconds(20)
    private static let pause = Duration.seconds(2)
    private static let answered = "answered"
    private static let cases = [
        Case(screen: "Home Screen: Photos, Camera, Mail, Settings", request: "Open the Clock app", action: "open", target: "clock"),
        Case(screen: "Clock: World Clock, Alarms, Stopwatch, Timers, Edit", request: "Show my timers", action: "tap", target: "timers"),
        Case(screen: "Settings: Wi-Fi, Bluetooth, Cellular, Battery, General", request: "Go to the battery settings", action: "tap", target: "battery"),
        Case(screen: "Calculator: 7, 8, 9, 4, 5, 6, 1, 2, 3, 0", request: "Go back to the Home Screen", action: "home", target: ""),
        Case(screen: "Clock, World Clock tab: Cairo 7:24 AM, New York 12:24 AM", request: "Open the world clock", action: "done", target: ""),
    ]
    private static let instructions = """
    You operate an iPhone for its owner. You get the texts on the screen and the owner's request, and choose the one next step.
    Use open to open an app that isn't on the screen, tap to tap a text that is on the screen, home to go to the Home Screen, \
    and done when the screen already shows what was asked for.
    """

    private(set) var report = Report()
    private(set) var isRunning = false
    @ObservationIgnored private var work: Task<Void, Never>?

    /// Why the model can't be used, or nil.
    static var obstacle: String? {
        AppleAssistant.obstacle
    }

    /// `isLive` tells whether a session is still running. Without one iOS puts the app to sleep behind other apps.
    func start(isLive: @escaping @MainActor () -> Bool) {
        guard !isRunning, Self.obstacle == nil else { return }
        isRunning = true
        report = Report()
        work = Task { [weak self] in
            await self?.run(isLive)
            guard let self else { return }
            isRunning = false
            save()
            AssistantReplies.apple.notifyStatus("The Apple Intelligence test is finished. Open Inky to see the result.")
        }
    }

    func cancel() { work?.cancel() }

    private func run(_ isLive: @MainActor () -> Bool) async {
        let model = SystemLanguageModel.default
        report.seesPictures = model.capabilities.contains(.vision)
        report.contextSize = model.contextSize
        UIDevice.current.isBatteryMonitoringEnabled = true
        report.isCharging = [.charging, .full].contains(UIDevice.current.batteryState)
        UIDevice.current.isBatteryMonitoringEnabled = false
        for index in 0..<Self.total {
            guard isLive() else { report.end = "The session ended before the test was finished."; return }
            report.answers.append(await ask(Self.cases[index % Self.cases.count], model))
            save()
            do { try await Task.sleep(for: Self.pause) } catch { break }
        }
        report.end = Task.isCancelled ? "Stopped." : "Finished."
    }

    private func ask(_ item: Case, _ model: SystemLanguageModel) async -> Answer {
        let start = ContinuousClock.now
        let wasBehind = UIApplication.shared.applicationState == .background
        var result = Self.answered, isRight = false
        do {
            let step = try await Self.step(for: item, model)
            let target = step.target.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            isRight = step.action == item.action && (item.target.isEmpty || target == item.target)
        } catch { result = Self.name(of: error) }
        // Counted as behind another app only when it was so from start to end.
        let isBehind = wasBehind && UIApplication.shared.applicationState == .background
        return Answer(background: isBehind, seconds: start.duration(to: .now) / .seconds(1), result: result, isRight: isRight)
    }

    private struct TooSlow: Error {}

    private static func step(for item: Case, _ model: SystemLanguageModel) async throws -> Step {
        let prompt = "Screen: \(item.screen)\nRequest: \(item.request)"
        return try await withThrowingTaskGroup(of: Step.self) { group in
            group.addTask {
                // A new session each time, so that the answers don't depend on each other.
                try await LanguageModelSession(model: model, instructions: instructions).respond(to: prompt, generating: Step.self).content
            }
            group.addTask {
                try await Task.sleep(for: patience)
                throw TooSlow()
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
    }

    private static func name(of error: Error) -> String {
        switch error {
        case is TooSlow: "no answer in 20 seconds"
        case is CancellationError: "stopped"
        case LanguageModelError.rateLimited: "refused: too many requests"
        case LanguageModelError.guardrailViolation, LanguageModelError.refusal: "refused by Apple’s safety rules"
        default: String(error.localizedDescription.prefix(120))
        }
    }

    private func save() {
        let folder = URL.applicationSupportDirectory.appending(path: "Muse")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(report).write(to: folder.appending(path: "apple-test.json"),
                                                   options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch { print("Inky could not save the Apple test.") }
    }
}

struct AppleTestView: View {
    let live: MuseLive
    @State private var test = AppleTest.shared

    var body: some View {
        Form {
            Section {
                if let obstacle = AppleTest.obstacle {
                    Label(obstacle, systemImage: "exclamationmark.triangle")
                } else if test.isRunning {
                    ProgressView(value: Double(test.report.answers.count), total: Double(AppleTest.total)) {
                        Text("\(test.report.answers.count) of \(AppleTest.total) answers")
                    }
                    Text("Now open any other app and stay there until the notification comes.").font(.headline)
                    Button("Stop the test", role: .destructive) { test.cancel() }
                } else {
                    Button("Start the test") {
                        live.isPaused = true
                        test.start { [weak live] in live?.phase == .live }
                    }
                    .disabled(live.phase != .live).accessibilityIdentifier("apple.start")
                    if live.phase != .live { Text("Start sharing first, then come back here.") }
                }
            } footer: {
                Text("This asks Apple’s on-device AI 20 short questions about made-up screens, to see whether it still answers while you use another app. It takes about 1 to 2 minutes, touches nothing and sends nothing. The session is paused meanwhile, and stays paused until you tap Resume.")
            }
            if !test.isRunning, !test.report.answers.isEmpty { results }
        }
        .settingsBackground()
        .navigationTitle("Apple Intelligence").navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private var results: some View {
        let behind = test.report.behind, all = test.report.answers
        Section {
            row("Answered behind another app", behind)
            row("Answered with Inky open", all.filter { !$0.background })
            LabeledContent("Right next step", value: "\(all.filter(\.isRight).count) of \(all.count)")
            LabeledContent("Can read pictures", value: test.report.seesPictures ? "Yes" : "No")
            LabeledContent("On power", value: test.report.isCharging ? "Yes" : "No")
        } header: {
            Text("Result")
        } footer: {
            Text(behind.isEmpty ? "You stayed in Inky, so the important part wasn’t tested. Run it again and open another app." : test.report.end)
        }
        let problems = Dictionary(grouping: all.filter { $0.result != "answered" }, by: \.result)
        if !problems.isEmpty {
            Section("Problems") {
                ForEach(problems.keys.sorted(), id: \.self) { LabeledContent($0, value: "\(problems[$0]?.count ?? 0)") }
            }
        }
    }

    private func row(_ title: String, _ answers: [AppleTest.Answer]) -> some View {
        let good = answers.filter { $0.result == "answered" }
        let average = good.map(\.seconds).reduce(0, +) / Double(max(1, good.count))
        return LabeledContent(title, value: answers.isEmpty ? "Not tested"
                              : "\(good.count) of \(answers.count)" + (good.isEmpty ? "" : String(format: ", %.1f s each", average)))
    }
}
