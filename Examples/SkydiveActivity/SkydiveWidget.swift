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
            .font(.subheadline)
            .lineLimit(textSize.isAccessibilitySize ? 1 : maxLines)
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

private struct NoteBadge: View {
    let note: SessionNote

    var body: some View {
        let symbol = note.kind == .help ? "exclamationmark.circle.fill" : "bubble.left.fill"
        let tint: Color = note.kind == .help ? .orange : .cyan
        Image(systemName:symbol)
            .font(.caption2)
            .foregroundStyle(tint)
            .accessibilityLabel(note.kind == .help ? "Inky needs help" : "Inky reply")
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
                        if let note = context.state.feedbackNote, note.needsAlert {
                            Text(context.state.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        }
                    }
                    if let issue = context.state.issue {
                        Text(issue.title).font(.subheadline).foregroundStyle(.secondary)
                    } else if let note = context.state.feedbackNote, note.needsAlert {
                        NotePreview(note:note)
                    } else {
                        Text(context.state.sharingActive ? "Sharing screen and microphone" : context.state.title)
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(systemName:"chevron.right").foregroundStyle(.secondary)
            }.padding(18)
            .widgetURL(context.state.feedbackNote?.kind == .reply || context.state.hasUnreadUpdate ? SkydiveAttributes.replyURL : nil)
        } dynamicIsland: { context in
            let hasReply = context.state.feedbackNote?.kind == .reply
            let previewLines = hasReply && context.state.issue == nil ? 4 : 3
            let smallBadge = Badge(provider:context.attributes.provider, size:22, unread:context.state.hasUnreadUpdate)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Badge(provider:context.attributes.provider, size:40, unread:context.state.hasUnreadUpdate)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if hasReply {
                        Link(destination:SkydiveAttributes.replyURL) {
                            Image(systemName:"chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width:44,height:44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Read full reply")
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing:3) {
                        Text("Inky").font(.headline)
                        if !hasReply {
                            Text(context.state.title).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment:.leading,spacing:4) {
                        if let issue = context.state.issue {
                            Text(issue.hint).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(context.state.feedbackNote == nil ? nil : 1)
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
                smallBadge
            } compactTrailing: {
                Group {
                    if let reply = context.state.feedbackNote, reply.kind == .reply {
                        CollapsedReply(note:reply)
                    } else if context.state.issue != nil {
                        Image(systemName:"exclamationmark.circle").foregroundStyle(.orange)
                            .accessibilityLabel(context.state.title)
                    } else if let note = context.state.feedbackNote, note.needsAlert {
                        NoteBadge(note:note)
                    } else if context.state.sharingActive {
                        Image(systemName:"mic.fill").foregroundStyle(.cyan).accessibilityLabel("Listening")
                    } else if context.state.phase == .voiceOff {
                        Image(systemName:"mic.slash.fill").accessibilityLabel(context.state.title)
                    } else if context.state.phase == .ready {
                        Image(systemName:"ellipsis")
                    } else {
                        Image(systemName:"pause.fill").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth:hasReply ? 70 : 22, maxHeight:22)
                .transaction { $0.animation = nil }
            } minimal: {
                if let reply = context.state.feedbackNote, reply.kind == .reply {
                    // A delivered reply may already be marked read. Keep a cue when the text cannot fit.
                    CollapsedReply(note:reply, minimalBadge:Badge(provider:context.attributes.provider, size:22, unread:true))
                } else {
                    smallBadge
                }
            }
            .widgetURL(hasReply || context.state.hasUnreadUpdate ? SkydiveAttributes.replyURL : nil)
        }
    }
}
