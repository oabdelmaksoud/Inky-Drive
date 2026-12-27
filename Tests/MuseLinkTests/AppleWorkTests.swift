import Foundation
import Testing
@testable import MuseLink

@MainActor
private final class Phone {
    var route: AppleRoute
    var moves: [AppleMove]
    var fact: String?
    /// What each app or tapped text leads to.
    var pages: [String: [String]] = ["Clock": ["World Clock", "Alarms", "Timers"], "World Clock": ["World Clock", "Cairo", "7:41 AM", "Alarms", "Timers"]]
    var page = ["Photos", "Mail"]
    var problems: [String: String] = [:]
    var busyFor = 0
    var acted: [MusePlan.Step] = [], asked = 0, pauses: [Double] = [], done: [[String]] = []

    init(_ route: AppleRoute = .ignore, _ moves: [AppleMove] = [], fact: String? = nil) {
        self.route = route
        self.moves = moves
        self.fact = fact
    }

    private func ask<T>(_ answer: () -> T) throws -> T {
        asked += 1
        if busyFor > 0 { busyFor -= 1; throw AppleBusy() }
        return answer()
    }

    var work: AppleWork {
        AppleWork(screen: { self.page }, act: { plan in
            for step in plan.steps {
                self.acted.append(step)
                let name: String? = switch step {
                case .open(let names): names.first
                case .tap(let labels): labels.first
                default: nil
                }
                if let name, let problem = self.problems[name] { return .init(worked: false, problem: problem, texts: self.page) }
                if case .tap(let labels) = step, !self.page.contains(labels[0]) {
                    return .init(worked: false, problem: "step 1: “\(labels[0])” did not appear", texts: self.page)
                }
                if let name, let next = self.pages[name] { self.page = next }
            }
            return .init(worked: true, problem: "", texts: self.page)
        }, mind: .init(route: { _ in try self.ask { self.route } }, answer: { _, _ in try self.ask { self.fact } },
                       tell: { _ in try self.ask { "Paris." } }, next: { _, _, done in
            self.done.append(done)
            return try self.ask { self.moves.removeFirst() }
        }), pause: { self.pauses.append($0) })
    }
}

private let clock = MusePlan.Step.open(names: ["Clock"])
private func tap(_ label: String) -> MusePlan.Step { .tap(labels: [label]) }

@MainActor @Suite struct AppleWorkTests {
    @Test func simpleRequestsNeedNoAI() async throws {
        let phone = Phone()
        #expect(try await phone.work.run("Open Clock, tap Timers, then go back to the Home Screen.") == .said("Done."))
        #expect(phone.asked == 0)
        #expect(phone.acted == [clock, tap("Timers"), .home])
    }

    @Test func aQuestionOpensTheAppAndReadsTheAnswer() async throws {
        let phone = Phone(.go(app: "Clock", path: ["World Clock"], want: .know, isGeneral: false), fact: "It’s 7:41 AM in Cairo.")
        #expect(try await phone.work.run("What time is it in Cairo?") == .said("It’s 7:41 AM in Cairo."))
        #expect(phone.acted == [clock, tap("World Clock")])
        #expect(phone.asked == 2)
    }

    @Test func aMissingAnswerIsNotMadeUp() async throws {
        let phone = Phone(.go(app: "Clock", path: [], want: .know, isGeneral: false))
        #expect(try await phone.work.run("What time is it in Oslo?") == .said("I opened Clock, but I can’t see the answer there."))
        #expect(phone.acted == [clock, .scroll(.down)])
    }

    @Test func aPageThatIsNotFoundIsReported() async throws {
        let phone = Phone(.go(app: "Clock", path: ["Lap times"], want: .see, isGeneral: false))
        guard case .said(let text) = try await phone.work.run("Show my lap times") else { Issue.record("no answer"); return }
        #expect(text.contains("couldn’t find “Lap times”"))
        #expect(phone.acted == [clock, tap("Lap times"), .scroll(.up), .back, .scroll(.down)])
    }

    /// iOS shrinks a tab bar after scrolling down, and its texts go with it.
    @Test func aHiddenTabBarIsBroughtBack() async throws {
        let phone = Phone(.go(app: "Clock", path: ["Alarms"], want: .see, isGeneral: false))
        phone.pages["Clock"] = ["Cairo", "7:41 AM"]
        phone.pages["Alarms"] = ["Alarms", "7:00 AM"]
        let work = AppleWork(screen: { phone.page }, act: { plan in
            if plan.steps == [.scroll(.up)] { phone.page = ["Cairo", "World Clock", "Alarms"] }
            return try await phone.work.act(plan)
        }, mind: phone.work.mind, pause: { _ in })
        #expect(try await work.run("Show my alarms") == .said("Here it is."))
        #expect(phone.acted == [clock, tap("Alarms"), .scroll(.up), tap("Alarms")])
    }

    @Test func aCommandMayBeFollowedByAQuestion() {
        let cuts = AppleCheck.commandThenQuestion("Open Clock. Tell me the time in Cairo")
        #expect(cuts.contains { $0.0 == "Open Clock" && $0.1 == "Tell me the time in Cairo" })
        #expect(AppleCheck.commandThenQuestion("Open Clock and tell me what time it is").first?.0 == "Open Clock")
        // A cut inside a plain question is harmless: its first part is no command.
        #expect(AppleCheck.commandThenQuestion("What time is it").allSatisfy { QuickRequest.plan(for: $0.0) == nil })
    }

    @Test func knownPagesNeedNoDirectionsFromTheModel() async throws {
        // The model points at the open page, as it did on the iPhone.
        let phone = Phone(.go(app: nil, path: [], want: .see, isGeneral: false))
        phone.pages["Stopwatch"] = ["Stopwatch", "Start"]
        phone.pages["Clock"] = ["World Clock", "Alarms", "Stopwatch", "Timers"]
        #expect(try await phone.work.run("Show the stopwatch") == .said("Here it is."))
        #expect(phone.acted == [clock, tap("Stopwatch")])
        #expect(KnownPlaces.find("When does my alarm go off?")?.path == ["Alarms"])
        #expect(KnownPlaces.find("Is there an update for my iPhone?")?.path == ["General", "Software Update"])
        #expect(KnownPlaces.find("Open Photos") == nil)
    }

    @Test func nothingDoneIsNotCalledASuccess() async throws {
        let phone = Phone(.go(app: nil, path: [], want: .see, isGeneral: false))
        guard case .said(let text) = try await phone.work.run("Show me that thing") else { Issue.record("no answer"); return }
        #expect(text.hasPrefix("I’m not sure where to find that"))
        #expect(phone.acted.isEmpty)
    }

    @Test func searchesAreCarriedOutWithoutTheModel() async throws {
        #expect(SearchRequest.find("Search the App Store for chess") == SearchRequest.find("Open the App Store and search for chess"))
        #expect(SearchRequest.find("Find me a chess game")?.app == "App Store")
        #expect(SearchRequest.find("Find me a chess game")?.query == "chess game")
        #expect(SearchRequest.find("Search the web for weather in Paris")?.query == "weather in Paris")
        #expect(SearchRequest.find("Look up pizza on Maps")?.app == "Maps")
        #expect(SearchRequest.find("Find an app for editing photos")?.query == "app for editing photos")
        for speech in ["Find my keys", "Get me a game plan", "Get out of this app", "Find the app settings", "Get back to the game",
                       "Search YouTube for cats and play the first one"] {
            #expect(SearchRequest.find(speech) == nil, "\(speech)")
        }
        #expect(SearchRequest.find("What time is it") == nil)
        let phone = Phone(.ignore)
        phone.pages["App Store"] = ["Today", "Games", "Search"]
        phone.pages["Search"] = ["Games, Apps and More", "chess"]
        guard case .said(let text) = try await phone.work.run("Search the App Store for chess") else { Issue.record("no answer"); return }
        #expect(text == "Here are the results for “chess” in App Store.")
        #expect(phone.acted.prefix(3) == [.open(names: ["App Store"]), tap("Search"), .type(text: "chess")])
    }

    @Test func aRequestMayNameTheAppFirst() {
        #expect(AppleCheck.afterOpening("Clock", in: "Open Clock and start the stopwatch") == "start the stopwatch")
        #expect(AppleCheck.afterOpening("Settings", in: "Go to Settings, then turn on dark mode") == "turn on dark mode")
        #expect(AppleCheck.afterOpening("Clock", in: "Start the stopwatch") == nil)
        #expect(AppleCheck.afterOpening("Notes", in: "Open the note called milk and eggs") == nil)
        #expect(AppleCheck.afterOpening("Settings", in: "Open Settings, please") == nil)
        #expect(AppleCheck.asksForPage("Open Bluetooth settings, please"))
        #expect(!AppleCheck.asksForPage("Open Clock and start the stopwatch"))
        #expect(AppleCheck.asksForPage("Open the stopwatch"))
    }

    @Test func aPageThatIsAlreadyOpenIsNotLeft() async throws {
        let phone = Phone(.go(app: "Settings", path: ["General", "About"], want: .see, isGeneral: false))
        phone.pages["Settings"] = ["Back", "About", "Software Update"]
        phone.pages["About"] = ["iOS Version"]
        #expect(try await phone.work.run("Show about") == .said("Here it is."))
        #expect(phone.acted == [.open(names: ["Settings"]), tap("About")])
    }

    /// The path may end with the switch itself, and a second tap would turn it back.
    @Test func aSwitchIsTappedOnce() async throws {
        let phone = Phone(.go(app: "Clock", path: ["Alarms"], want: .change, isGeneral: false), [.act(tap("Alarms"))])
        _ = try await phone.work.run("Turn it on")
        #expect(phone.acted == [clock, tap("Alarms")])
        #expect(phone.done.first == ["tapped “Alarms”"])
    }

    @Test func askingAboutASwitchNeverTapsIt() async throws {
        let phone = Phone(.go(app: "Settings", path: ["Battery", "Low Power Mode"], want: .know, isGeneral: false), fact: "It’s on.")
        phone.pages["Settings"] = ["Wi-Fi", "Battery"]
        phone.pages["Battery"] = ["Battery", "Low Power Mode"]
        #expect(try await phone.work.run("Is low power mode on?") == .said(AppleWork.unreadable))
        #expect(phone.acted == [.open(names: ["Settings"]), tap("Battery")])
    }

    @Test func itWaitsWhileAppleRefusesAndThenGoesOn() async throws {
        let phone = Phone(.go(app: nil, path: [], want: .know, isGeneral: true))
        phone.busyFor = 2
        #expect(try await phone.work.run("What is the capital of France?") == .said("Paris."))
        #expect(phone.pauses == [5, 10])
    }

    @Test func itGivesUpWhenAppleKeepsRefusing() async throws {
        let phone = Phone()
        phone.busyFor = 100
        #expect(try await phone.work.run("What time is it in Cairo?") == .said(AppleWork.tired))
        #expect(phone.acted.isEmpty)
    }

    @Test func stepsEnd() async throws {
        let phone = Phone(.go(app: nil, path: [], want: .change, isGeneral: false), Array(repeating: .act(.scroll(.down)), count: 20))
        _ = try await phone.work.run("Find the oldest one")
        #expect(phone.acted.count == AppleWork.mostSteps)
    }

    @Test func aProtectedActionEndsTheRequest() async throws {
        let phone = Phone(.go(app: nil, path: [], want: .change, isGeneral: false), [.act(tap("Send")), .act(tap("Send"))])
        phone.problems["Send"] = "step 1: “Send” is protected. " + MuseSafety.howToAllow
        #expect(try await phone.work.run("Send it to Sara") == .said(AppleWork.protected))
        #expect(phone.acted == [tap("Send")])
    }

    @Test func sideTalkIsIgnored() async throws {
        #expect(try await Phone().work.run("Did you eat yet?") == .ignored)
        // Even when it sounds like a command for a moment.
        let phone = Phone()
        phone.problems["door"] = "no installed app has that name"
        #expect(try await phone.work.run("Open the door") == .ignored)
    }

    @Test func stopIsUnderstood() {
        #expect(["Stop.", "stop it", "Please cancel that", "never mind"].allSatisfy(QuickRequest.isStop))
        #expect(!["stop the timer", "cancel my order", "don't stop"].contains(where: QuickRequest.isStop))
    }

    @Test(arguments: ["open my latest email", "open the timers tab", "Open Bluetooth settings please", "tap it", "set a timer", "open Clock and call Sara", "buy milk",
                      "delete everything", "", "open", "get home", "take me home", "home"])
    func unclearRequestsAreNotSimple(_ request: String) { #expect(QuickRequest.plan(for: request) == nil) }

    @Test(arguments: [("please go back", MusePlan.Step.back), ("Can you open Safari please?", .open(names: ["Safari"])), ("Go home", .home),
                      ("scroll up", .scroll(.up)), ("Open the Calculator app.", .open(names: ["Calculator"]))])
    func politeRequestsAreSimple(_ request: String, _ step: MusePlan.Step) { #expect(QuickRequest.plan(for: request)?.steps == [step]) }
}

@Suite struct AppleCheckTests {
    @Test func inventedNumbersAreNoticed() {
        #expect(!AppleCheck.isBacked("It’s 3:15 PM in Cairo.", by: ["Clock", "12:40"]))
        #expect(AppleCheck.isBacked("It’s 7:41 AM in Cairo.", by: ["Cairo", "7:41 AM"]))
    }

    @Test func askingForAPageIsNotAQuestion() {
        #expect(AppleCheck.asksForPage("Go to the battery settings"))
        #expect(!AppleCheck.asksForPage("What time is it?"))
        #expect(!AppleCheck.asksForPage("Open Calendar and tell me what is next"))
    }
}

@Suite struct QuickFactTests {
    private var phone: QuickFact.Phone {
        .init(now: Date(timeIntervalSince1970: 1_798_264_860), zone: TimeZone(identifier: "America/New_York")!, locale: Locale(identifier: "en_US"),
              battery: 0.8, isCharging: false, isLowPower: true, system: "27.0")
    }
    private func plain(_ request: String) -> String? {
        QuickFact.answer(request, phone)?.replacingOccurrences(of: "\u{202F}", with: " ")
    }

    @Test(arguments: ["What time is it in Cairo?", "Tell me what time it is in Cairo.", "What’s the time in Cairo right now?", "time in Cairo",
                      "What is the current time in Cairo, Egypt?"])
    func theTimeElsewhere(_ request: String) { #expect(plain(request)?.hasPrefix("It’s 8:01 AM in Cairo") == true) }

    @Test func otherFacts() {
        #expect(plain("What time is it?") == "It’s 1:01 AM.")
        #expect(plain("What time is it in New York?") == "It’s 1:01 AM in New York.")
        #expect(plain("How much battery do I have left?") == "Your battery is at 80%.")
        #expect(plain("Is low power mode on?") == "Low Power Mode is on.")
        #expect(plain("Which iOS version do I have?") == "This iPhone has iOS 27.0.")
        #expect(plain("What's the date today?")?.contains("December") == true)
    }

    @Test(arguments: ["What time is it in Narnia?", "What time is my meeting?", "Turn on low power mode", "What time does the store open?", "time in"])
    func otherQuestionsGoOn(_ request: String) { #expect(plain(request) == nil) }
}
