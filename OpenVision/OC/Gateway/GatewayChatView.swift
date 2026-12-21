// OpenVision OC - GatewayChatView.swift
// The Chat tab (decision 85): typed chat with your OpenClaw agent, streaming. GatewayChat keeps the
// messages; this draws them in the style of History. While you're at the newest message the list
// keeps it in view as bubbles grow, shrink or the keyboard opens, and it never rests past its end
// (decision 99).

import OVCore
import SwiftUI

struct GatewayChatView: View {
    @ObservedObject private var chat = GatewayChat.shared
    @ObservedObject private var gateway = GatewayService.shared
    @State private var draft = ""
    @State private var scrollPosition = ScrollPosition(edge: .bottom)
    @State private var scrollPhase = ScrollPhase.idle
    /// False once you scroll up to read, true again when you scroll back to the newest message.
    @State private var followsNewest = true

    var body: some View {
        NavigationStack {
            Group {
                if chat.transcript.messages.isEmpty {
                    empty
                } else {
                    messages
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom) { inputBar }
            .navigationTitle("Chat")
            .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear { gateway.start() }
    }

    // MARK: - Messages

    private var empty: some View {
        ContentUnavailableView(
            gateway.isPaired ? "Ask your agent" : "Not paired yet",
            systemImage: "bubble.left.and.bubble.right",
            description: Text(gateway.isPaired
                ? "Type a message below."
                : "Go to Settings, AI Backend, OpenClaw Settings and tap Pair.")
        )
    }

    private var messages: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(chat.transcript.messages) { message in
                    ChatBubble(
                        message: message,
                        retry: chat.canRetry(message) ? { _ = chat.retry(message) } : nil
                    )
                }
            }
            .padding()
        }
        .scrollPosition($scrollPosition)
        // Opens on the newest message, and keeps the end in place as the content changes size.
        .defaultScrollAnchor(.bottom)
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
        .onScrollPhaseChange { _, phase, context in
            scrollPhase = phase
            if phase == .idle {
                followsNewest = ChatScrollPlace(context.geometry).isAtEnd
            }
        }
        // A bubble that grows or shrinks after layout, or the keyboard, can move the end out of
        // view: go back to it while you're reading the newest message, or whenever the list shows
        // nothing but space past its end.
        .onScrollGeometryChange(for: ChatScrollPlace.self, of: { ChatScrollPlace($0) }, action: { _, place in
            if scrollPhase == .idle, place.needsScrollToEnd(following: followsNewest) {
                scrollPosition.scrollTo(edge: .bottom)
            }
        })
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: - Input

    private var inputBar: some View {
        VStack(spacing: 8) {
            if gateway.isPaired, !gateway.connectionState.isUsable {
                Text(gateway.connectionState.description)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("chat.connection")
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Message", text: $draft, axis: .vertical)
                    .lineLimit(1...5)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 18))
                    .accessibilityIdentifier("chat.input")
                if chat.transcript.isWaitingForReply {
                    Button("Stop", systemImage: "stop.circle.fill") { chat.stop() }
                        .labelStyle(.iconOnly)
                        .font(.title)
                        .tint(.red)
                        .accessibilityIdentifier("chat.stop")
                }
                Button("Send", systemImage: "arrow.up.circle.fill", action: send)
                    .labelStyle(.iconOnly)
                    .font(.title)
                    .disabled(!canSend)
                    .accessibilityIdentifier("chat.send")
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var canSend: Bool {
        gateway.isPaired && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() {
        guard canSend else { return }
        chat.send(draft)
        draft = ""
    }
}

/// Where the chat list rests, from its scroll geometry: enough to tell whether the newest message is
/// in view, or the list shows only space past its end. Pure, so its rules are unit tests.
struct ChatScrollPlace: Equatable {
    /// How near the end still counts as reading the newest message.
    static let slack: CGFloat = 40

    var offset: CGFloat
    var contentHeight: CGFloat
    var containerHeight: CGFloat
    var topInset: CGFloat
    var bottomInset: CGFloat

    /// The offset that shows the end of the content, or its top when it all fits.
    var endOffset: CGFloat {
        max(contentHeight + bottomInset - containerHeight, -topInset)
    }

    /// True when the newest message is in view, or nearly.
    var isAtEnd: Bool {
        offset >= endOffset - Self.slack
    }

    /// True when the list rests past the end of its content, showing blank space.
    var isPastEnd: Bool {
        offset > endOffset + 1
    }

    /// True when the list should go back to its end: it rests past it, or you were reading the newest
    /// message and it has moved out of view.
    func needsScrollToEnd(following: Bool) -> Bool {
        isPastEnd || (following && !isAtEnd)
    }
}

extension ChatScrollPlace {
    init(_ geometry: ScrollGeometry) {
        self.init(
            offset: geometry.contentOffset.y,
            contentHeight: geometry.contentSize.height,
            containerHeight: geometry.containerSize.height,
            topInset: geometry.contentInsets.top,
            bottomInset: geometry.contentInsets.bottom
        )
    }
}

private struct ChatBubble: View {
    let message: ChatTranscript.Message
    /// Sends a failed message again.
    let retry: (() -> Void)?

    private var isUser: Bool { message.role == .user }

    var body: some View {
        HStack {
            if isUser {
                Spacer(minLength: 40)
            }
            VStack(alignment: isUser ? .trailing : .leading, spacing: 4) {
                if !message.text.isEmpty || message.status == .streaming {
                    bubbleText
                        .textSelection(.enabled)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(isUser ? AnyShapeStyle(Theme.buttonGradient) : AnyShapeStyle(Color(.systemGray5)))
                        .foregroundStyle(isUser ? Color.black.opacity(0.9) : Color.primary)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                }
                if let note {
                    Text(note)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if let retry {
                    Button("Send again", action: retry)
                        .font(.caption)
                }
            }
            if !isUser {
                Spacer(minLength: 40)
            }
        }
    }

    /// Your text as typed; the agent's as Markdown, parsed less often while it grows.
    @ViewBuilder
    private var bubbleText: some View {
        if message.text.isEmpty {
            Text("…")
        } else if isUser {
            Text(message.text)
        } else {
            MarkdownText(text: message.text, isStreaming: message.status == .streaming)
        }
    }

    private var note: String? {
        switch message.status {
        case .sending: return "Sending…"
        case .stopped: return "Stopped"
        case .failed(let reason): return reason
        case .unanswered: return ChatTranscript.unansweredNote
        case .incomplete: return ChatTranscript.incompleteNote
        case .sent, .streaming, .complete: return nil
        }
    }
}
