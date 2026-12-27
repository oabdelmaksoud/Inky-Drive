import MuseLink
import SwiftUI

@MainActor @Observable final class InkyLibrary {
    static let shared = InkyLibrary()
    struct Memory: Codable, Identifiable {
        let id: UUID
        let name: String
        let value: String
    }
    private struct Archive: Codable {
        var routines: [InkyRoutine] = []
        var memories: [Memory] = []
    }
    private var archive = Archive()
    var routines: [InkyRoutine] { archive.routines }
    var memories: [Memory] { archive.memories }
    private(set) var error: String?
    private(set) var teaching = false
    private(set) var draft: [String] = []
    private(set) var interrupted = false
    private let url = URL.applicationSupportDirectory.appending(path: "InkyRoutines.json")

    init() {
        if FileManager.default.fileExists(atPath: url.path) {
            do { archive = try JSONDecoder().decode(Archive.self, from: Data(contentsOf: url)) }
            catch { self.error = "Couldn’t read saved routines. Unlock and reopen Inky." }
        }
    }

    func saveMemories(_ items: [Memory]) -> Bool {
        write(Archive(routines: routines, memories: items))
    }

    func save(_ list: [InkyRoutine]) -> Bool {
        write(Archive(routines: list, memories: memories))
    }

    private func write(_ updated: Archive) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(updated).write(to: url, options: [.atomic, .completeFileProtection])
            archive = updated
            error = nil
            return true
        } catch {
            self.error = "Couldn’t save routines. Check storage and reopen Inky."
            return false
        }
    }

    func begin() { draft = []; teaching = true; interrupted = false }
    func finish() { teaching = false }
    func discard() { teaching = false; interrupted = false; draft = [] }

    func observe(_ plan: MusePlan, reply: MuseReply) {
        guard teaching else { return }
        guard reply.succeeded, (reply.body["payload"] as? [String: Any])?["settled"] as? Bool == true,
              let lines = InkyRoutine.demonstration(plan), draft.count + lines.count <= 15 else {
            teaching = false
            interrupted = true
            return
        }
        draft += lines
    }
}

struct InkyToolsButton: View {
    let model: ProbeModel
    @Binding var presented: Bool
    var body: some View {
        Button { presented = true } label: {
            Image(systemName: InkyLibrary.shared.teaching ? "record.circle" : "square.stack.3d.up")
                .font(.title3).frame(width: 44, height: 44)
        }
        .accessibilityLabel("Routines, guide and diagnostics")
        .onChange(of: SkydiveLaunch.tools.pending, initial: true) { _, _ in
            if SkydiveLaunch.tools.consume() { presented = true }
        }
        .sheet(isPresented: $presented) { InkyStudio(model: model) }
    }
}

private struct InkyStudio: View {
    let model: ProbeModel
    @Environment(\.dismiss) private var dismiss
    @State private var guide = false
    @State private var editing: InkyRoutine?
    @State private var newRoutine = false
    @State private var demoDraft = false
    private let library = InkyLibrary.shared

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { guide = true } label: { Label("Practice and draw", systemImage: "pencil.tip") }
                } footer: { Text("Try a practice screen or mark up your own screenshot. No pairing required.") }
                Section {
                    if let error = library.error { Text(error).foregroundStyle(.red) }
                    ForEach(library.routines) { item in
                        Button { editing = item } label: {
                            VStack(alignment: .leading) {
                                Text(item.name)
                                Text("\(item.lines.count) steps").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }.onDelete { offsets in
                        var list = library.routines
                        list.remove(atOffsets: offsets)
                        _ = library.save(list)
                    }
                    Button("New routine", systemImage: "plus") { newRoutine = true }
                        .disabled(library.error != nil)
                } header: { Text("Autopilot") } footer: {
                    Text("Start sharing with the wand and say “Run routine” followed by its name. Inky runs saved steps locally with your current approval settings. Say “Stop” to cancel. If a screen check fails, say “Resume routine” within a minute.")
                }
                Section {
                    if library.teaching {
                        Button("Stop learning") { library.finish() }
                    } else if library.draft.isEmpty && !library.interrupted {
                        Button("Learn from my next wand session") { library.begin(); dismiss() }
                    }
                    if library.interrupted { Text("Learning stopped at an unsupported or unconfirmed action.") }
                    if !library.draft.isEmpty {
                        Button("Review \(library.draft.count) learned steps") { demoDraft = true }
                            .disabled(library.teaching || library.error != nil)
                    }
                    if library.teaching || library.interrupted || !library.draft.isEmpty {
                        Button("Discard", role: .destructive) { library.discard() }
                    }
                } footer: {
                    Text("Demonstrate with wand voice commands, starting with Open. Inky keeps app names, button labels and navigation in memory until you save or discard them. Avoid private labels. Typed text and manual touches aren’t learned.")
                }
                MemorySection()
                InkyPreflight(model: model)
            }
            .navigationTitle("Inky tools")
            .toolbar { Button("Done") { dismiss() } }
            .sheet(isPresented: $guide) { InkyGuide() }
            .sheet(item: $editing) { RoutineEditor(item: $0) }
            .sheet(isPresented: $newRoutine) { RoutineEditor() }
            .sheet(isPresented: $demoDraft) { RoutineEditor(learned: true) }
        }
    }
}

private struct RoutineEditor: View {
    @Environment(\.dismiss) private var dismiss
    private let library = InkyLibrary.shared
    let id: UUID
    let learned: Bool
    @State private var name: String
    @State private var script: String

    init(item: InkyRoutine? = nil, learned: Bool = false) {
        id = item?.id ?? UUID()
        self.learned = learned
        _name = State(initialValue: item?.name ?? "")
        let lines = learned ? InkyLibrary.shared.draft + ["See "] : item?.lines ?? ["Open Settings", "Tap General", "See About"]
        _script = State(initialValue: lines.joined(separator: "\n"))
    }

    var body: some View {
        let item = InkyRoutine(id: id, name: name, script: script)
        let speakable = WandShortcut.parse("Run routine " + name) == .run(InkyRoutine.key(name))
        let duplicate = library.routines.contains { $0.id != id && InkyRoutine.key($0.name) == InkyRoutine.key(name) }
        NavigationStack {
            Form {
                TextField("Spoken name", text: $name)
                if !name.isEmpty && !speakable { Text("Use a short name without connecting words, such as Morning check.").foregroundStyle(.red) }
                if duplicate { Text("Choose another name.").foregroundStyle(.red) }
                Section {
                    TextEditor(text: $script).frame(minHeight: 195).autocorrectionDisabled()
                } header: { Text("Steps") } footer: {
                    Text("Use a name of up to 40 letters, digits or spaces. Write 2–16 lines. Start with Open and an app. Use Tap or See with a visible label, Scroll up, Scroll down or Back. End with See and the label that confirms the result.")
                }
                if let error = library.error { Text(error).foregroundStyle(.red) }
                Text("Review each step. Hands-free settings may allow actions without confirmation. Saved labels are stored on this device.")
            }
            .navigationTitle("Routine")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let item, library.save(library.routines.filter { $0.id != id } + [item]) else { return }
                        if learned { library.discard() }
                        dismiss()
                    }.disabled(item == nil || duplicate || !speakable)
                }
            }
        }
    }
}


private struct MemorySection: View {
    private let library = InkyLibrary.shared
    @State private var name = ""
    @State private var value = ""

    var body: some View {
        let key = InkyRoutine.key(name)
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        Section {
            ForEach(library.memories) { item in
                DisclosureGroup(item.name) { Text(verbatim: item.value) }
            }.onDelete { offsets in
                var items = library.memories
                items.remove(atOffsets: offsets)
                _ = library.saveMemories(items)
            }
            DisclosureGroup("Remember a preference") {
                TextField("Name, such as coffee order", text: $name)
                TextField("What to remember", text: $value, axis: .vertical)
                Button("Remember") {
                    let item = InkyLibrary.Memory(id: UUID(), name: key, value: text)
                    if library.saveMemories(library.memories + [item]) { name = ""; value = "" }
                }
                .disabled(library.error != nil || WandShortcut.parse("Recall my " + key) != .recall(key) || key.isEmpty || key.count > 40 || text.isEmpty || text.count > 240 ||
                          library.memories.contains { $0.name == key })
            }
        } header: { Text("Personal memory") } footer: {
            Text("With the wand, say “Recall my coffee order” or “Repeat your answer”. Memories are read as replies and never executed. Replies may appear in history and on the Lock Screen. Avoid private information.")
        }
    }
}
