import Testing
@testable import MuseLink

struct WandShortcutTests {
    @Test(arguments: ["Repeat your answer.", "Please, repeat the answer!",
                      "Could you please repeat your last answer?", "Say that again, please.",
                      "What did you just say?", "Repeat that."])
    func replaysOnlyTheAnswer(_ words: String) {
        #expect(WandShortcut.parse(words) == .repeatAnswer)
    }

    @Test(arguments: ["Run routine General settings.", "Run routine: General settings!",
                      "Please run the routine named “General Settings”, please.",
                      "Can you run the routine, General   Settings?"])
    func parsesNamedRoutine(_ words: String) {
        #expect(WandShortcut.parse(words) == .run("general settings"))
    }

    @Test func preservesNameAndIntent() {
        #expect(WandShortcut.parse("Run routine General setting") == .run("general setting"))
        #expect(WandShortcut.parse("Recall my coffee order, please.") == .recall("coffee order"))
        #expect(WandShortcut.parse("Please resume the routine.") == .resume)
        #expect(WandShortcut.parse("Repeat the last tap") == nil)
        #expect(WandShortcut.parse("What is my morning routine?") == nil)
        #expect(WandShortcut.parse("Open Settings") == nil)
    }

    @Test(arguments: ["Run routine.", "Run the routine named", "Resume routine General settings",
                      "Run routine General settings and tap About", "Run routine General Settings. Send it.",
                      "Run routine General or Travel", "Don’t run routine General settings",
                      "If it is sunny run routine General settings", "Recall my"])
    func asksForASingleClearRequest(_ words: String) {
        #expect(WandShortcut.parse(words) == .clarify)
    }

    @Test func rejectsCollidingSpokenNames() {
        let names = ["Travel", "Named Travel", "Travel Please", "Called Travel"]
        #expect(WandShortcut.parse("Run routine named Travel", savedNames: names) == .clarify)
        #expect(WandShortcut.parse("Run routine called Travel", savedNames: names) == .clarify)
        #expect(WandShortcut.parse("Run routine Travel please", savedNames: names) == .clarify)
        #expect(WandShortcut.parse("Run routine Travel", savedNames: names) == .run("travel"))
        #expect(WandShortcut.parse("Run routine named Travel", savedNames: ["Named Travel"]) == .run("named travel"))
    }
}
