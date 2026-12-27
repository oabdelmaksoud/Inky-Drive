import ImageIO
import MuseLink
import PhotosUI
import SwiftUI

/// Practice and annotate in memory. Nothing in this sheet can dispatch phone actions.
struct InkyGuide: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var selection: PhotosPickerItem?
    @State private var image: CGImage?
    @State private var labels: [MuseText] = []
    @State private var query = ""
    @State private var step = 0
    @State private var tool = Tool.point
    @State private var marks: [Mark] = []
    @State private var current: Mark?
    @State private var loading = false
    @State private var issue: String?
    @FocusState private var searching: Bool

    private enum Tool: String, CaseIterable {
        case point = "Point", arrow = "Arrow", circle = "Circle", pen = "Pen"
    }

    private struct Mark {
        let tool: Tool
        var points: [CGPoint]

        func path(in size: CGSize) -> Path {
            let line = points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
            var path = Path()
            guard let a = line.first, let b = line.last else { return path }
            switch tool {
            case .point:
                path.addEllipse(in: CGRect(x: a.x - 9, y: a.y - 9, width: 18, height: 18))
            case .pen:
                path.addLines(line)
            case .circle:
                path.addEllipse(in: CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).standardized)
            case .arrow:
                path.move(to: a)
                path.addLine(to: b)
                let angle = atan2(b.y - a.y, b.x - a.x)
                let head = min(18, hypot(b.y - a.y, b.x - a.x) * 0.4)
                for delta in [-0.5, 0.5] {
                    path.move(to: b)
                    path.addLine(to: CGPoint(x: b.x - head * cos(angle + delta), y: b.y - head * sin(angle + delta)))
                }
            }
            return path
        }
    }

    private var matches: [MuseText] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty ? [] : labels.filter { $0.text.localizedStandardContains(term) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if let image {
                    HStack {
                        TextField("Find text in the picture", text: $query)
                            .focused($searching).textFieldStyle(.roundedBorder)
                            .submitLabel(.search).autocorrectionDisabled()
                            .disabled(labels.isEmpty)
                        if !query.isEmpty {
                            Text("\(matches.count) found").font(.caption)
                            Button("Clear", systemImage: "xmark.circle.fill") { query = "" }
                                .labelStyle(.iconOnly)
                        }
                    }
                    Image(decorative: image, scale: 1)
                        .resizable().scaledToFit()
                        .overlay { annotations }
                        .clipped()
                        .accessibilityLabel("Selected image")
                } else {
                    practice
                        .overlay { annotations.allowsHitTesting(tool != .point) }
                        .disabled(loading)
                }

                if loading {
                    ProgressView("Reading picture on this iPhone")
                } else {
                    Text(issue ?? hint).font(.footnote).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                Picker("Markup", selection: $tool) {
                    ForEach(Tool.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                HStack {
                    PhotosPicker(selection: $selection, matching: .images) {
                        Label("Choose screenshot", systemImage: "photo")
                    }
                    .disabled(loading)
                    Spacer()
                    Button("Undo", systemImage: "arrow.uturn.backward") {
                        if !marks.isEmpty { marks.removeLast() }
                    }
                    .labelStyle(.iconOnly).disabled(marks.isEmpty)
                }
                .buttonStyle(.bordered)
                Text("Practice only. Inky reads the picture on this device and keeps no copy.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding()
            .privacySensitive()
            .opacity(scene == .active ? 1 : 0)
            .navigationTitle("Visual guide")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Reset") {
                        selection = nil
                        reset()
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task(id: selection) {
                if let selection { await read(selection) }
            }
            .onChange(of: tool) { current = nil }
        }
    }

    private var hint: String {
        if tool != .point { return "Drag to draw. Switch to Point to keep exploring." }
        if image != nil { return "Tap a word to highlight it, or search for a label." }
        return step == 2 ? "Complete. No phone settings changed." : "Follow the highlighted rows to find Text Size."
    }

    private var practice: some View {
        let rows = step == 0 ? ["General", "Display & Brightness", "Accessibility"] : ["Text Size", "Bold Text", "Appearance"]
        return VStack(spacing: 12) {
            Text("Practice").font(.caption.bold()).foregroundStyle(.secondary)
            if step == 2 {
                Label("Text Size", systemImage: "checkmark.circle.fill").font(.title2.bold())
                Button("Try again") { reset() }.buttonStyle(.borderedProminent)
            } else {
                Text(step == 0 ? "Settings" : "Display & Brightness").font(.headline)
                ForEach(rows, id: \.self) { row in
                    let target = row == (step == 0 ? "Display & Brightness" : "Text Size")
                    Button {
                        step += 1
                        marks.removeAll()
                    } label: {
                        HStack {
                            Text(row)
                            Spacer()
                            Image(systemName: "chevron.right")
                        }
                        .padding(12)
                        .background(.background, in: RoundedRectangle(cornerRadius: 14))
                        .overlay { RoundedRectangle(cornerRadius: 14).stroke(target ? Color.accentColor : .clear, lineWidth: 2) }
                    }
                    .accessibilityHint(target ? "Next practice step" : "")
                    .disabled(!target || tool != .point)
                }
            }
        }
        .disabled(tool != .point)
        .padding().frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 22))
    }

    private var annotations: some View {
        GeometryReader { proxy in
            let hits = matches
            Canvas { context, size in
                for hit in hits {
                    let rect = hit.box.applying(CGAffineTransform(scaleX: size.width, y: size.height))
                    let box = Path(roundedRect: rect.insetBy(dx: -2, dy: -2), cornerRadius: 4)
                    context.fill(box, with: .color(.yellow.opacity(0.35)))
                    context.stroke(box, with: .color(.orange), lineWidth: 2)
                }
                for mark in marks + (current.map { [$0] } ?? []) {
                    let path = mark.path(in: size)
                    context.stroke(path, with: .color(.black.opacity(0.7)), lineWidth: 5)
                    context.stroke(path, with: .color(.cyan), lineWidth: 3)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                let size = proxy.size
                guard size.width > 0, size.height > 0 else { return }
                let p = CGPoint(x: min(1, max(0, value.location.x / size.width)),
                                y: min(1, max(0, value.location.y / size.height)))
                if current == nil { current = Mark(tool: tool, points: [p]) }
                if tool != .point { current?.points.append(p) }
            }.onEnded { _ in
                searching = false
                defer { current = nil }
                guard let mark = current, let p = mark.points.first else { return }
                if tool == .point {
                    let size = proxy.size
                    guard size.width > 0, size.height > 0 else { return }
                    let near = labels.filter { $0.box.insetBy(dx: -6 / size.width, dy: -6 / size.height).contains(p) }
                    func distance(_ hit: MuseText) -> CGFloat {
                        hypot((hit.center.x - p.x) * size.width, (hit.center.y - p.y) * size.height)
                    }
                    query = near.min { distance($0) < distance($1) }?.text ?? ""
                    if !query.isEmpty { return }
                }
                if marks.count == 100 { marks.removeFirst() }
                marks.append(mark)
            })
        }
    }

    private func reset() {
        image = nil
        labels = []
        issue = nil
        query = ""
        marks.removeAll()
        current = nil
        tool = .point
        step = 0
        loading = false
    }

    private func read(_ item: PhotosPickerItem) async {
        reset()
        loading = true
        defer {
            if !Task.isCancelled {
                loading = false
                selection = nil
            }
        }
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let preview = await Task.detached(priority: .userInitiated, operation: {
                      Self.preview(data)
                  }).value else { throw CocoaError(.fileReadCorruptFile) }
            try Task.checkCancellation()
            image = preview
            let text = try await MuseScreenReader.texts(in: preview)
            try Task.checkCancellation()
            labels = text
            if text.isEmpty { issue = "No text found. You can still mark the picture." }
        } catch {
            guard !Task.isCancelled else { return }
            issue = image == nil ? "Couldn’t load that picture. Choose another." : "Couldn’t read the text. Markup is still available."
        }
    }

    // Apply EXIF orientation before both display and OCR so their coordinates agree.
    nonisolated private static func preview(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2400
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
