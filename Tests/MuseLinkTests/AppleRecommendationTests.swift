import Testing
@testable import MuseLink

@MainActor @Suite struct AppleRecommendationTests {
    let request = "Open Amazon and find me a good game to buy"
    let listings = ["Ticket to Ride", "4.8 stars", "$40", "Catan", "4.7 stars", "$35"]

    @Test func keepsAppAndExtractsQuery() {
        let search = SearchRequest.find(request)
        #expect(search?.app == "Amazon")
        #expect(search?.recommend == true)
        #expect(search?.query == "game")
        #expect(SearchRequest.find("Open the Amazon Shopping app, then find me a good board game to buy.")?.query == "board game")
        #expect(SearchRequest.find("Find me the best puzzle game on the App Store")?.recommend == true)
        #expect(SearchRequest.find("Open YouTube and find me a good tutorial")?.app == "YouTube")
        #expect(SearchRequest.find("Search Amazon for chess")?.recommend == false)
        #expect(SearchRequest.find("Open Amazon and find me a good game and buy it") == nil)
    }

    @Test func delayedImagesNeverRepeatInput() async throws {
        var pages = [["Search Amazon"], ["game", "Search"], listings]
        var steps = [MusePlan.Step]()
        let work = AppleWork(screen: { pages.removeFirst() }, act: { plan in
            steps += plan.steps
            return .init(worked: true, problem: "", texts: steps.last == .type(text: "game") ? ["game", "Search"] : [])
        }, mind: mind { page in
            #expect(page == listings)
            return "Ticket to Ride"
        }, pause: { _ in Issue.record("Unexpected model cooldown") })
        let result = try await work.run(request)
        #expect(result == .said("I’d suggest “Ticket to Ride” from the results in Amazon."))
        #expect(steps == [.open(names: ["Amazon"]), .tap(labels: ["Search Amazon", "Search or ask a question", "Search"]),
                          .type(text: "game"), .tap(labels: ["Search"])])
        #expect(pages.isEmpty)
    }

    @Test func avoidsRefocusingTheFieldOrBuying() async throws {
        var steps = [MusePlan.Step]()
        let work = AppleWork(screen: { [] }, act: { plan in
            steps += plan.steps
            let page = steps.last == .tap(labels: ["games"]) ? listings : ["game", "game", "game buy now", "games"]
            return .init(worked: true, problem: "", texts: page)
        }, mind: mind { _ in "Catan" }, pause: { _ in })
        #expect(try await work.run(request) == .said("I’d suggest “Catan” from the results in Amazon."))
        #expect(steps.count == 4)
        #expect(steps.last == .tap(labels: ["games"]))
    }

    @Test func noTapWhenFieldIsGoneOrOnlyQueryIsVisible() async throws {
        for page in [["Search", "Buy now"], ["game", "game", "game add to cart"]] {
            var actions = 0
            let work = AppleWork(screen: { [] }, act: { _ in
                actions += 1
                return .init(worked: true, problem: "", texts: page)
            }, mind: mind { _ in Issue.record("No listings"); return nil }, pause: { _ in })
            _ = try await work.run(request)
            #expect(actions == 2)
        }
    }

    @Test func loadingPageIsNotAskedAboutTwice() async throws {
        let loading = ["Sort", "Filter", "Loading"]
        var reads = [loading, listings], asked = 0
        let work = AppleWork(screen: { reads.removeFirst() }, act: { plan in
            let page = plan.steps.last == .tap(labels: ["Search"]) ? loading : ["game", "Search"]
            return .init(worked: true, problem: "", texts: page)
        }, mind: mind { page in
            asked += 1
            return page == listings ? "Catan" : nil
        }, pause: { _ in })
        #expect(try await work.run(request) == .said("I’d suggest “Catan” from the results in Amazon."))
        #expect(asked == 2)
    }

    @Test func refusesInventedTitle() async throws {
        let work = AppleWork(screen: { [] }, act: { plan in
            let page = plan.steps.last == .tap(labels: ["Search"]) ? listings : ["game", "Search"]
            return .init(worked: true, problem: "", texts: page)
        }, mind: mind { _ in "A fictional product for $50" }, pause: { _ in })
        guard case .said(let text) = try await work.run(request) else { Issue.record("Missing reply"); return }
        #expect(text.contains("couldn’t verify"))
    }

    @Test func noResultsNeverBecomeRecommendations() async throws {
        var actions = 0
        let work = AppleWork(screen: { [] }, act: { _ in
            actions += 1
            return .init(worked: true, problem: "", texts: ["game", "Search"])
        }, mind: mind { _ in Issue.record("No results to read"); return nil }, pause: { _ in })
        guard case .said(let text) = try await work.run(request) else { Issue.record("Missing reply"); return }
        #expect(text.contains("couldn’t verify"))
        #expect(actions == 3)
    }

    @Test func protectionStopsSearch() async throws {
        var actions = 0
        let work = AppleWork(screen: { [] }, act: { _ in
            actions += 1
            return .init(worked: false, problem: MuseSafety.howToAllow, texts: [])
        }, mind: mind { _ in Issue.record("Search was blocked"); return nil }, pause: { _ in })
        #expect(try await work.run(request) == .said(AppleWork.protected))
        #expect(actions == 1)
    }

    private func mind(_ answer: @escaping ([String]) -> String?) -> AppleWork.Mind {
        .init(route: { _ in Issue.record("Unexpected route"); return .ignore },
              answer: { _, page in answer(page) },
              tell: { _ in Issue.record("General knowledge cannot verify listings"); return "" },
              next: { _, _, _ in Issue.record("No product actions allowed"); return .impossible })
    }
}
