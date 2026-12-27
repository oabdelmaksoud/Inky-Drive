import ActivityKit
import SwiftUI
import WidgetKit

private struct Badge: View {
    let provider: SkydiveAttributes.Provider?
    let size: CGFloat
    let unread: Bool

    private var artwork: (asset: String, name: String, symbol: String?) {
        switch provider {
        case .chatGPT: ("IslandChatGPT", "ChatGPT", nil)
        case .muse: ("IslandMuse", "Muse", nil)
        case .claude: ("IslandClaude", "Claude", nil)
        case .iphone: ("SkydiveIcon", "On this iPhone", "iphone")
        case .gemini: ("SkydiveIcon", "Gemini", "sparkle")
        case .openAI: ("SkydiveIcon", "OpenAI API", "chevron.left.forwardslash.chevron.right")
        case .openRouter: ("SkydiveIcon", "OpenRouter", "arrow.triangle.branch")
        case nil: ("SkydiveIcon", "Inky", nil)
        }
    }

    var body: some View {
        Image(artwork.asset)
            .renderingMode(.original)
            .resizable()
            .scaledToFit()
            .frame(width:size,height:size)
            .overlay(alignment:.bottomLeading) {
                if let symbol = artwork.symbol {
                    Image(systemName:symbol)
                        .font(.system(size:size * 0.26, weight:.bold))
                        .foregroundStyle(.white)
                        .frame(width:size * 0.46,height:size * 0.46)
                        .background(.indigo, in:Circle())
                }
            }
            .overlay(alignment:.topTrailing) {
                if unread {
                    Circle()
                        .fill(Color(red:0.53, green:0.67, blue:0.78))
                        .frame(width:size * 0.36, height:size * 0.36)
                        .overlay(Circle().stroke(.black, lineWidth:1))
                }
            }
            .accessibilityElement(children:.ignore)
            .accessibilityLabel(unread ? "\(artwork.name), unread update" : artwork.name)
    }
}

private struct NotePreview: View {
    let note: SessionNote
    var maxLines = 3
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        Text(verbatim:note.text)
            .font(.subheadline.weight(.medium))
            .lineLimit(textSize.isAccessibilitySize ? 1 : maxLines)
            .allowsTightening(true)
            .fixedSize(horizontal:false,vertical:true)
            .privacySensitive()
    }
}

// Screen recording can move this activity into the minimal slot. Ask SwiftUI
// to measure the complete text before choosing a presentation for that slot.
private struct CollapsedReply: View {
    let note: SessionNote
    var minimalBadge: Badge?

    private func line(_ value: String, size: CGFloat) -> some View {
        Text(verbatim: value)
            .font(.system(size: size, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .fixedSize()
    }

    var body: some View {
        let minimal = minimalBadge != nil
        let words = note.text.split(whereSeparator: { $0.isWhitespace })
        ViewThatFits {
            line(note.text, size: minimal ? 12 : 13)
            line(note.text, size: 10).fontWidth(.condensed)
            line(note.text, size: 9).fontWidth(.compressed)
            if words.count == 2 {
                VStack(spacing: 0) {
                    line(String(words[0]), size: 9)
                    line(String(words[1]), size: 9)
                }
            }
            // The enclosing widget URL opens the full answer in the inbox.
            if let minimalBadge {
                minimalBadge
            } else {
                Image(systemName: "text.bubble.fill")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.cyan)
            }
        }
        .frame(maxWidth: minimal ? 36 : 70, maxHeight: minimal ? 26 : 22, alignment: .center)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: note.text))
        .accessibilityHint("Open the full reply")
        .privacySensitive()
    }
}

private struct SessionStatus: View {
    let state: SkydiveAttributes.ContentState

    private var indicator: (symbol: String, tint: Color) {
        if let issue = state.issue {
            switch issue {
            case .screen, .touch: return ("arrow.triangle.2.circlepath", .orange)
            case .muted, .interrupted: return ("mic.slash.fill", .orange)
            case .confirmation, .safety: return ("hand.raised.fill", .orange)
            default: return ("exclamationmark.circle.fill", .orange)
            }
        }
        if let progress = state.progress {
            switch progress {
            case .checking: return ("viewfinder", .cyan)
            case .scrolling: return ("arrow.up.arrow.down", .cyan)
            case .working, .step: return ("ellipsis.circle.fill", .cyan)
            }
        }
        switch state.phase {
        case .sharing: return ("waveform", .cyan)
        case .voiceOff: return ("mic.slash.fill", .secondary)
        case .ready: return ("ellipsis", .secondary)
        case .paused: return ("pause.fill", .secondary)
        case .feedback(let note):
            switch note.kind {
            case .help: return ("exclamationmark.circle.fill", .orange)
            case .done: return ("checkmark.circle.fill", .mint)
            case .progress: return ("ellipsis.circle.fill", .cyan)
            case .reply: return ("text.bubble.fill", .cyan)
            }
        }
    }

    var body: some View {
        Image(systemName:indicator.symbol)
            .foregroundStyle(indicator.tint)
            .accessibilityLabel(state.title)
    }
}

@main struct SkydiveWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for:SkydiveAttributes.self) { context in
            HStack(spacing:14) {
                Badge(provider:context.attributes.provider, size:48, unread:context.state.hasUnreadUpdate)
                VStack(alignment:.leading,spacing:3) {
                    HStack(spacing:6) {
                        Text("Inky").font(.headline)
                        SessionStatus(state:context.state).font(.caption).accessibilityHidden(true)
                        Text(context.state.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let issue = context.state.issue {
                        Text(issue.hint).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    } else if let note = context.state.feedbackNote, note.needsAlert || note.kind == .done {
                        NotePreview(note:note)
                    } else if context.state.sharingActive {
                        Text("Sharing screen and microphone")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(systemName:"chevron.right").foregroundStyle(.secondary)
            }.padding(18)
            .widgetURL(context.state.feedbackNote?.kind == .reply || context.state.hasUnreadUpdate ? SkydiveAttributes.replyURL : nil)
        } dynamicIsland: { context in
            let hasReply = context.state.feedbackNote?.kind == .reply
            let previewLines = context.state.issue != nil ? 2 : (hasReply ? 4 : 3)
            let smallBadge = Badge(provider:context.attributes.provider, size:22, unread:context.state.hasUnreadUpdate)
            let statusBadge = smallBadge
                .overlay(alignment:.bottomTrailing) {
                    if context.state.issue != nil || context.state.progress != nil || context.state.feedbackNote?.kind == .help {
                        SessionStatus(state:context.state)
                            .font(.system(size:10, weight:.bold))
                            .padding(1).background(.black, in:Circle())
                    }
                }
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Badge(provider:context.attributes.provider, size:40, unread:context.state.hasUnreadUpdate)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if hasReply {
                        Link(destination:SkydiveAttributes.replyURL) {
                            Text("Read")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1).minimumScaleFactor(0.8)
                                .foregroundStyle(.cyan)
                                .frame(width:44,height:44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Read full reply")
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing:3) {
                        Text("Inky").font(.headline)
                        if !hasReply || context.state.issue != nil || context.state.progress != nil {
                            Text(context.state.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment:.leading,spacing:4) {
                        if let issue = context.state.issue {
                            Text(issue.hint).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        if case .feedback(let note) = context.state.phase {
                            NotePreview(note:note,maxLines:previewLines)
                                .multilineTextAlignment(hasReply ? .center : .leading)
                                .frame(maxWidth:.infinity,alignment:hasReply ? .center : .leading)
                        }
                    }
                    .padding(.horizontal,8).padding(.bottom,6)
                }
            } compactLeading: {
                if hasReply { statusBadge } else { smallBadge }
            } compactTrailing: {
                Group {
                    if let reply = context.state.feedbackNote, reply.kind == .reply {
                        CollapsedReply(note:reply)
                    } else {
                        SessionStatus(state:context.state)
                    }
                }
                .frame(maxWidth:hasReply ? 70 : 22, maxHeight:22)
                .transaction { $0.animation = nil }
            } minimal: {
                if context.state.issue != nil {
                    statusBadge
                } else if let reply = context.state.feedbackNote, reply.kind == .reply {
                    // A delivered reply may already be marked read. Keep a cue when the text cannot fit.
                    CollapsedReply(note:reply, minimalBadge:Badge(provider:context.attributes.provider, size:22, unread:true))
                } else {
                    statusBadge
                }
            }
            .widgetURL(hasReply || context.state.hasUnreadUpdate ? SkydiveAttributes.replyURL : nil)
        }
    }
}
