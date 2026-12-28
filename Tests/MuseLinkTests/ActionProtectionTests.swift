import Foundation
import Testing
@testable import MuseLink

struct ActionProtectionTests {
    @Test func transactionPermissionIsSeparateAndRevocable() throws {
        let routes: [ActionApprovalRoute] = [.muse, .iphone, .iphoneWithMuse] + CloudProvider.allCases.map(ActionApprovalRoute.cloud)
        let keys = routes.map { TransactionPermission.key(for: $0.key) } + [TransactionPermission.chatGPTKey]
        let extreme = routes.map { TransactionPermission.extremeKey(for: $0.key) } + [TransactionPermission.chatGPTExtremeKey]
        #expect(Set(extreme).count == extreme.count)
        #expect(Set(extreme).isDisjoint(with: keys + routes.map(\.key)))
        #expect(Set(keys).count == keys.count)
        #expect(Set(keys).isDisjoint(with: routes.map(\.key)))
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = TransactionPermission.key(for: ActionApprovalRoute.muse.key)
        #expect(SessionApproval(key: key, generation: 1, defaults: defaults) == nil)
        defaults.set(true, forKey: key)
        #expect(SessionApproval(key: ActionApprovalRoute.muse.key, generation: 1, defaults: defaults) == nil)
        let session = try #require(SessionApproval(key: key, generation: 1, defaults: defaults))
        #expect(session.allows(key: key, generation: 1, defaults: defaults))
        #expect(!session.allows(key: key, generation: 2, defaults: defaults))
        #expect(!session.allows(key: TransactionPermission.chatGPTKey, generation: 1, defaults: defaults))
        defaults.set(false, forKey: key)
        #expect(!session.allows(key: key, generation: 1, defaults: defaults))
    }

    @Test func extremeRequiresOneMatchingActionWithoutSecretsOrConflicts() throws {
        let coordinates = try #require(MuseCoordinates(pixelWidth: 1200, pixelHeight: 2400, scale: 3))
        let box = CGRect(x: 0.45, y: 0.48, width: 0.1, height: 0.04)
        func permits(_ label: String, requested: String? = nil, extra: [MuseText] = [], double: Bool = false,
                     holding: Bool = false, icon: Bool = false, enabled: Bool = true) -> Bool {
            let target = MuseText(label, box)
            var reading = ScreenReading("1\t0\t0\n")!
            reading.elements = [ScreenElement(depth: 1, kind: .button, name: label, value: "",
                frame: CGRect(x: 180, y: 384, width: 40, height: 32), isEnabled: enabled,
                isVisible: true, isFocused: false, isSelected: false)]
            return TransactionPermission.permitsExtendedTap(at: target.center, seen: (icon ? [] : [target]) + extra,
                named: icon ? [target] : [], reading: reading, coordinates: coordinates,
                requested: requested ?? label, double: double, holding: holding)
        }
        for label in ["Submit", "Delete item", "Buy now", "Post", "Allow Once", "Pay", "Install", "حذف", "購入"] {
            #expect(permits(label))
            #expect(permits(label, icon: true))
        }
        for label in ["Send", "Send money", "Confirm", "OK", "Erase iPhone", "Trust", "Delete account"] {
            #expect(!permits(label))
        }
        #expect(!permits("Submit", requested: "Post"))
        #expect(!permits("Submit", double: true))
        #expect(!permits("Submit", holding: true))
        #expect(!permits("Submit", icon: true, enabled: false))
        #expect(!permits("Submit", extra: [MuseText("Submit", box.offsetBy(dx: 0, dy: 0.2))]))
        #expect(!permits("Submit", extra: [MuseText("Password", box.offsetBy(dx: 0, dy: 0.2))]))
        #expect(!permits("Submit", extra: [MuseText("Other", box)]))
    }

    @Test func extremeKeyboardChecksFocusAndSecrets() {
        let texts = [MuseText("Search", .zero)]
        var reading = ScreenReading("1\t0\t0\n")!
        func focused(_ name: String) -> ScreenElement {
            ScreenElement(depth: 1, kind: .field, name: name, value: "", frame: nil, isEnabled: true,
                          isVisible: true, isFocused: true, isSelected: false)
        }
        #expect(TransactionPermission.permitsExtendedEdit(texts: texts, reading: nil, alignment: .nothing))
        #expect(!TransactionPermission.permitsExtendedEdit(texts: [MuseText("Password", .zero)], reading: nil, alignment: .nothing))
        #expect(!TransactionPermission.permitsExtendedEdit(replacing: true, texts: texts, reading: nil, alignment: .nothing))
        #expect(!TransactionPermission.permitsExtendedEdit(key: .enter, texts: texts, reading: reading, alignment: .added(0)))
        reading.elements = [focused("Search")]
        for key in [MuseKey.enter, .backspace, .undo, .space] {
            #expect(TransactionPermission.permitsExtendedEdit(key: key, texts: texts, reading: reading, alignment: .added(0)))
        }
        #expect(TransactionPermission.permitsExtendedEdit(replacing: true, texts: texts, reading: reading, alignment: .added(0)))
        #expect(!TransactionPermission.permitsExtendedEdit(key: .enter, texts: [MuseText("Send", .zero)], reading: reading, alignment: .added(0)))
        for key in [MuseKey.enter, .backspace, .undo] {
            #expect(!TransactionPermission.permitsExtendedEdit(key: key, texts: texts, reading: reading, alignment: .disagreed))
        }
        #expect(!TransactionPermission.permitsExtendedEdit(replacing: true, texts: texts, reading: reading, alignment: .nothing))
        reading.elements = [focused("Password")]
        #expect(!TransactionPermission.permitsExtendedEdit(texts: texts, reading: reading, alignment: .added(0)))
    }

    @Test func onlyClearTransactionLabelsQualify() {
        for label in TransactionPermission.labels.union(["Send", "  BUY Now ", "Delete", "Purchase", "إرسال", "حذف", "購入"]) {
            #expect(TransactionPermission.matches(label))
            #expect(MuseSafety().refusal(tapOn: label) != nil, "Unprotected transaction label: \(label)")
        }
        for label in ["", "Allow", "OK", "Pay", "Delete account", "Send password", "Send money", "Confirm", "Install", "Reset", "Unsend"] {
            #expect(!TransactionPermission.matches(label))
        }
    }

    @Test func transactionPermissionRequiresOneUnambiguousVisibleTap() {
        let box = CGRect(x: 0.4, y: 0.47, width: 0.2, height: 0.06)
        let send = MuseText("Send", box)
        #expect(TransactionPermission.matches(at: point, in: [send]))
        #expect(TransactionPermission.matches(at: CGPoint(x: 0.62, y: 0.54), in: [send]))
        #expect(!TransactionPermission.matches(at: CGPoint(x: 0.65, y: 0.5), in: [send]))
        #expect(!TransactionPermission.matches(at: point, in: [MuseText("Allow", box)]))
        let password = MuseText("Password", box.offsetBy(dx: 0, dy: -0.3))
        func permits(_ seen: [MuseText], named: [MuseText] = [], requested: String? = nil,
                     double: Bool = false, hold: Bool = false) -> Bool {
            TransactionPermission.permitsTap(at: point, seen: seen, named: named, requested: requested, double: double, holding: hold)
        }
        #expect(permits([send]))
        #expect(permits([send], requested: "SEND"))
        #expect(!permits([send], requested: "Delete"))
        #expect(!permits([send], double: true))
        #expect(!permits([send], hold: true))
        #expect(!permits([], named: [send]))
        #expect(!permits([send, password]))
        #expect(!permits([send], named: [MuseText("Allow", box)]))
        #expect(!permits([send, MuseText("Delete", box)]))
        #expect(!permits([MuseText("Send", box.offsetBy(dx: 0.2, dy: 0))]))
    }

    @Test func namedSendNeedsTheFreshDraftAndOneMatchingButton() throws {
        let coordinates = try #require(MuseCoordinates(pixelWidth: 1200, pixelHeight: 2400, scale: 3))
        let frame = CGRect(x: 340, y: 480, width: 44, height: 44)
        let icon = MuseText("Send", CGRect(x: 0.85, y: 0.6, width: 0.11, height: 0.055))
        let draft = MuseText("Hello", CGRect(x: 0.15, y: 0.62, width: 0.2, height: 0.02))
        let secret = MuseText("Password", draft.box.offsetBy(dx: 0, dy: -0.3))
        func allows(_ label: String = "Send", requested: String? = "Send", body: String = "Hello",
                    kind: ScreenElement.Kind = .button, enabled: Bool = true, visible: Bool = true,
                    moved: Bool = false, complete: Bool = true, double: Bool = false, hold: Bool = false,
                    seen: [MuseText]? = nil, extra: [MuseText] = []) -> Bool {
            var reading = ScreenReading(complete ? "1\t0\t0\n" : "1\t1\t0\n")!
            reading.elements = [ScreenElement(depth: 1, kind: kind, name: label, value: "",
                frame: moved ? frame.offsetBy(dx: 0, dy: -100) : frame,
                isEnabled: enabled, isVisible: visible, isFocused: false, isSelected: false)]
            return TransactionPermission.permitsMessageIcon(at: icon.center, seen: seen ?? [draft],
                named: [MuseText(label, icon.box)] + extra, reading: reading, coordinates: coordinates,
                draft: body, requested: requested, double: double, holding: hold)
        }
        #expect(allows())
        #expect(allows("Send message", requested: "Send message"))
        #expect(!allows(requested: nil))
        #expect(!allows(requested: "Send money"))
        #expect(!allows(body: "Goodbye"))
        #expect(!allows(seen: []))
        #expect(!allows(seen: [draft, secret]))
        #expect(!allows(seen: [draft, MuseText("Delete", icon.box)]))
        #expect(!allows(seen: [MuseText(draft.text, draft.box.offsetBy(dx: 0, dy: -0.2))]))
        #expect(!allows(extra: [MuseText("Attachment", icon.box)]))
        #expect(!allows(extra: [MuseText("Send message", icon.box.offsetBy(dx: 0, dy: -0.2))]))
        #expect(!allows(kind: .link))
        #expect(!allows(enabled: false))
        #expect(!allows(visible: false))
        #expect(!allows(moved: true))
        #expect(!allows(complete: false))
        #expect(!allows(double: true))
        #expect(!allows(hold: true))
        for label in ["Buy", "Delete", "Resend", "Return", "Send money", "Send email", "Send attachment"] {
            #expect(!allows(label, requested: label))
        }
    }

    @Test func sessionApprovalIsOptInAndScopedToOneRouteAndPairing() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let routes: [ActionApprovalRoute] = [.muse, .iphone, .iphoneWithMuse] + CloudProvider.allCases.map(ActionApprovalRoute.cloud)
        #expect(ActionApprovalRoute.muse.key == "skymuse.autonomy.muse.autoApproveAll")
        #expect(Set(routes.map(\.key)).count == routes.count)
        for route in routes {
            #expect(SessionApproval(key: route.key, generation: 1, defaults: defaults) == nil)
            defaults.set(true, forKey: route.key)
        }
        for route in routes {
            let session = try #require(SessionApproval(key: route.key, generation: 1, defaults: defaults))
            for current in routes {
                #expect(session.allows(key: current.key, generation: 1, defaults: defaults) == (route.key == current.key))
            }
            #expect(!session.allows(key: nil, generation: 1, defaults: defaults))
            #expect(!session.allows(key: route.key, generation: 2, defaults: defaults))
            defaults.set(false, forKey: route.key)
            #expect(!session.allows(key: route.key, generation: 1, defaults: defaults))
        }
    }

    private let point = CGPoint(x: 0.5, y: 0.5)
    private let grid = MuseGrid(cells: Array(repeating: 0, count: 48 * 96))
    private let changed = MuseGrid(cells: Array(repeating: 128, count: 48 * 96))

    @Test func protectedActionsAskByDefault() {
        for policy in ActionAutonomy.allCases { #expect(policy.asks(.protected)) }
        #expect(ActionAutonomy.guided.asks(.navigation))
        #expect(!ActionAutonomy.balanced.asks(.navigation))
        #expect(ActionAutonomy.balanced.asks(.edit))
        #expect(!ActionAutonomy.handsFree.asks(.edit))
    }

    @Test func automaticApprovalCoversEveryEffectWithoutChangingTheSavedMode() {
        for mode in ActionAutonomy.allCases {
            for effect in [ActionAutonomy.Effect.navigation, .edit, .protected] {
                let expected = switch effect {
                case .navigation: mode == .guided
                case .edit: mode != .handsFree
                case .protected: true
                }
                #expect(mode.asks(effect, autoApproveAll: false) == expected)
                #expect(!mode.asks(effect, autoApproveAll: true))
                #expect(mode.asks(effect) == expected)
            }
        }
    }

    @Test func targetMustStillMatch() {
        let box = CGRect(x: 0.4, y: 0.47, width: 0.2, height: 0.06)
        let original = ActionSnapshot(grid: grid, point: point, texts: [MuseText("Send", box)])
        #expect(original.matches(ActionSnapshot(grid: grid, point: point, texts: [MuseText("Send", box.offsetBy(dx: 0.002, dy: 0))])))
        #expect(!original.matches(ActionSnapshot(grid: grid, point: point, texts: [MuseText("Pay", box)])))
        #expect(!original.matches(ActionSnapshot(grid: grid, point: point, texts: [MuseText("Send", box.offsetBy(dx: 0.02, dy: 0))])))
        #expect(!original.matches(ActionSnapshot(grid: changed, point: point, texts: [MuseText("Send", box)])))
        #expect(!original.matches(ActionSnapshot(grid: grid, point: point, texts: [])))
    }

    @Test func onlyRoutineHandsFreeTapsCanUseVerifiedCalculatorKeys() {
        for mode in ActionAutonomy.allCases {
            #expect(mode.canUseVerifiedCalculatorKey(sensitive: false, hasTyped: false, double: false, holding: false) == (mode == .handsFree))
            #expect(!mode.canUseVerifiedCalculatorKey(sensitive: true, hasTyped: false, double: false, holding: false))
            #expect(!mode.canUseVerifiedCalculatorKey(sensitive: false, hasTyped: true, double: false, holding: false))
            #expect(!mode.canUseVerifiedCalculatorKey(sensitive: false, hasTyped: false, double: true, holding: false))
            #expect(!mode.canUseVerifiedCalculatorKey(sensitive: false, hasTyped: false, double: false, holding: true))
        }
    }

    @Test func calculatorAliasesStayWithinVerifiedKeys() {
        let clear = MuseText("C", CGRect(x: 0.36, y: 0.45, width: 0.04, height: 0.03))
        let allClear = MuseText("AC", clear.box)
        let key = MuseText("8", CGRect(x: 0.36, y: 0.55, width: 0.04, height: 0.03))
        for label in ["C", "AC", "аС", " c "] {
            #expect(MuseText.calculatorMatches(label, keys: []) == nil)
            #expect(MuseText.calculatorMatches(label, keys: [key, clear]) == [clear])
            #expect(MuseText.calculatorMatches(label, keys: [key, allClear]) == [allClear])
            #expect(MuseText.calculatorMatches(label, keys: [key]) == [])
        }
        for (label, symbol) in [("-", "−"), ("*", "×"), ("x", "×"), ("/", "÷"), ("+", "+"), ("%", "%"), ("=", "=")] {
            let button = MuseText(symbol, key.box)
            #expect(MuseText.calculatorMatches(label, keys: [key, button]) == [button])
        }
        #expect(MuseText.calculatorMatches("8", keys: [clear, key]) == [key])
        #expect(MuseText.calculatorMatches("3", keys: [clear, key]) == [])
        #expect(MuseText.calculatorMatches("Clear history", keys: [clear, key]) == nil)
        let safety = MuseSafety()
        #expect(safety.refusal(tapOn: "C") == nil)
        #expect(safety.refusal(tapOn: "AC") == nil)
        #expect(safety.refusal(tapOn: "Clear history") != nil)
    }

    @Test func keyboardApprovalChecksRecipientEvenOnAnIdenticalThumbnail() {
        let box = CGRect(x: 0.3, y: 0.12, width: 0.4, height: 0.04)
        let original = ActionSnapshot(grid: grid, point: nil, texts: [MuseText("Alice", box)])
        #expect(original.matches(ActionSnapshot(grid: grid, point: nil, texts: [MuseText("Alice", box)])))
        #expect(!original.matches(ActionSnapshot(grid: grid, point: nil, texts: [MuseText("Bob", box)])))
    }

    @Test func nearMissesStopUntilProgress() throws {
        let coordinates = try #require(MuseCoordinates(pixelWidth: 1200, pixelHeight: 2400, scale: 3))
        var taps = RepeatedTapGuard()
        #expect(taps.record(point: point, coordinates: coordinates, grid: grid) == true)
        #expect(taps.record(point: CGPoint(x: 0.54, y: 0.51), coordinates: coordinates, grid: grid) == true)
        #expect(taps.record(point: CGPoint(x: 0.49, y: 0.5), coordinates: coordinates, grid: grid) == false)
        #expect(taps.record(point: point, coordinates: coordinates, grid: grid) == false)
        #expect(taps.record(point: point, coordinates: coordinates, grid: changed) == true)
        #expect(taps.record(point: CGPoint(x: 0.8, y: 0.5), coordinates: coordinates, grid: changed) == true)
    }
}
