// OpenVision OC - MarkdownText.swift
// The agent's Markdown in Chat and History (docs/fork/DECISIONS.md 94): Apple's own parser,
// AttributedString(markdown:) with full syntax, its runs grouped into blocks by presentationIntent.
// Headings, lists (nested ones indented), code blocks, quotes and paragraphs with their bold,
// italics, inline code on a light background, and links. Only http, https and mailto links can be
// tapped; any other link shows as plain text with its address after it, and images never load
// (decision 100). A single newline is a line break, as in chat apps, so a poem keeps its lines.
// While a reply grows it is parsed again at most a few times a second, then once more when it
// ends. A message's blocks are worked out as it is drawn, so a row in a lazy list has its height
// from its first layout (decision 99).

import Foundation
import SwiftUI

/// One block of a parsed message.
struct MarkdownBlock: Equatable, Identifiable {
    enum Kind: Equatable {
        case paragraph
        case heading(level: Int)
        case code
    }

    let id: Int
    let kind: Kind
    /// "•" or "1." for a list item's first block, "" for its later ones, nil outside lists.
    let marker: String?
    /// How many lists contain it.
    let depth: Int
    let isQuote: Bool
    let content: AttributedString
}

/// Parses the agent's Markdown into blocks. Pure, so its rules are unit tests.
enum MarkdownBlocks {
    /// The link schemes that can be tapped.
    static let tappableSchemes: Set<String> = ["http", "https", "mailto"]
    /// Behind inline code: a light tint of the text colour, so it stands out in light and dark mode.
    static let codeBackground = Color.primary.opacity(0.1)

    /// `text`'s blocks, or one plain paragraph when it can't be parsed.
    static func parse(_ text: String) -> [MarkdownBlock] {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard let parsed = try? AttributedString(markdown: lineBreaksKept(text), options: options) else {
            return [plainBlock(text)]
        }
        var groups: [(intent: PresentationIntent?, content: AttributedString)] = []
        for run in parsed.runs {
            let piece = AttributedString(parsed[run.range])
            if let last = groups.last, last.intent == run.presentationIntent {
                groups[groups.count - 1].content += piece
            } else {
                groups.append((run.presentationIntent, piece))
            }
        }
        var markedItems = Set<Int>()
        var blocks: [MarkdownBlock] = []
        for group in groups {
            let block = makeBlock(id: blocks.count, intent: group.intent, content: group.content, markedItems: &markedItems)
            if !block.content.characters.isEmpty {
                blocks.append(block)
            }
        }
        return blocks.isEmpty && !text.isEmpty ? [plainBlock(text)] : blocks
    }

    /// The text with its Markdown marks taken out, blocks joined with a space: for a one-line
    /// preview.
    static func plainText(_ text: String) -> String {
        parse(text)
            .map { String($0.content.characters).replacingOccurrences(of: "\n", with: " ") }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True when a link to `url` may be tapped.
    static func isTappable(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return tappableSchemes.contains(scheme)
    }

    /// Ends every line that has text after it with a hard break, outside fenced code, so a single
    /// newline shows as a line break instead of a space.
    static func lineBreaksKept(_ text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        var inFence = false
        for index in lines.indices {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                continue
            }
            guard !inFence, index + 1 < lines.count, !trimmed.isEmpty else { continue }
            let next = lines[index + 1].trimmingCharacters(in: .whitespaces)
            guard !next.isEmpty, !lines[index].hasSuffix("  "), !lines[index].hasSuffix("\\") else { continue }
            lines[index] += "  "
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Internals

    private static func plainBlock(_ text: String) -> MarkdownBlock {
        MarkdownBlock(id: 0, kind: .paragraph, marker: nil, depth: 0, isQuote: false, content: AttributedString(text))
    }

    private static func makeBlock(
        id: Int,
        intent: PresentationIntent?,
        content: AttributedString,
        markedItems: inout Set<Int>
    ) -> MarkdownBlock {
        // Components run from the innermost to the outermost.
        let components = intent?.components ?? []
        var kind = MarkdownBlock.Kind.paragraph
        var marker: String?
        var depth = 0
        var isQuote = false
        var itemIndex: Int?
        for (index, component) in components.enumerated() {
            switch component.kind {
            case .codeBlock:
                kind = .code
            case let .header(level):
                kind = .heading(level: level)
            case .blockQuote:
                isQuote = true
            case .orderedList, .unorderedList:
                depth += 1
            case .listItem:
                if itemIndex == nil {
                    itemIndex = index
                }
            default:
                break
            }
        }
        if let itemIndex, case let .listItem(ordinal) = components[itemIndex].kind {
            let item = components[itemIndex].identity
            if markedItems.insert(item).inserted {
                // The list that holds the item is the next list outward.
                let list = components[(itemIndex + 1)...].first { component in
                    component.kind == .orderedList || component.kind == .unorderedList
                }
                marker = list?.kind == .orderedList ? "\(ordinal)." : "•"
            } else {
                marker = ""
            }
        }
        var cleaned = untappableLinksSpelledOut(content)
        for run in cleaned.runs {
            if run.imageURL != nil {
                cleaned[run.range].imageURL = nil
            }
            if run.inlinePresentationIntent?.contains(.code) == true {
                cleaned[run.range][AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self] = codeBackground
            }
        }
        if kind == .code {
            while cleaned.characters.last == "\n" {
                cleaned.characters.removeLast()
            }
        }
        return MarkdownBlock(id: id, kind: kind, marker: marker, depth: depth, isQuote: isQuote, content: cleaned)
    }

    /// `content` with each link that can't be tapped made plain, its address after its text, as in
    /// "phone link (tel:+10000000000)"; a link whose text is its address shows once.
    private static func untappableLinksSpelledOut(_ content: AttributedString) -> AttributedString {
        var result = AttributedString()
        for (link, range) in content.runs[\.link] {
            var piece = AttributedString(content[range])
            if let link, !isTappable(link) {
                piece.link = nil
                let address = link.absoluteString
                if String(piece.characters).trimmingCharacters(in: .whitespaces) != address {
                    piece += AttributedString(" (\(address))")
                }
            }
            result += piece
        }
        return result
    }
}

/// When a growing text may be parsed again: at most once per `interval`.
struct MarkdownThrottle: Equatable {
    static let interval = Duration.milliseconds(300)

    private(set) var lastParse: ContinuousClock.Instant?

    /// How long to wait before the next parse; zero when one may run now.
    func delay(at now: ContinuousClock.Instant) -> Duration {
        guard let lastParse else { return .zero }
        let next = lastParse + Self.interval
        return next > now ? next - now : .zero
    }

    mutating func parsed(at now: ContinuousClock.Instant) {
        lastParse = now
    }
}

/// Parsed blocks of finished messages, so a list that rebuilds its rows doesn't parse them again.
@MainActor
private enum MarkdownCache {
    static let limit = 100
    static var blocks: [String: [MarkdownBlock]] = [:]
    static var order: [String] = []

    static func blocks(for text: String) -> [MarkdownBlock] {
        if let cached = blocks[text] {
            return cached
        }
        let parsed = MarkdownBlocks.parse(text)
        blocks[text] = parsed
        order.append(text)
        if order.count > limit {
            blocks[order.removeFirst()] = nil
        }
        return parsed
    }
}

/// The agent's Markdown, block by block.
struct MarkdownText: View {
    let text: String
    /// True while the reply grows: it is then parsed at most once per `MarkdownThrottle.interval`.
    var isStreaming = false

    /// A growing reply's latest parse, and the text it waits to parse.
    @State private var latest: [MarkdownBlock]?
    @State private var growing = ""
    @State private var throttle = MarkdownThrottle()
    @State private var pending: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(shownBlocks) { block in
                MarkdownBlockView(block: block)
            }
        }
        .onChange(of: text) {
            growing = text
            refresh()
        }
        .onChange(of: isStreaming) {
            growing = text
            refresh()
        }
        .onDisappear {
            pending?.cancel()
            pending = nil
        }
    }

    private var shownBlocks: [MarkdownBlock] {
        Self.blocks(for: text, isStreaming: isStreaming, latest: latest)
    }

    /// What a message shows, worked out as it is drawn so the row is the right height from its first
    /// layout: a finished message's blocks from the cache, a growing one's latest parse, or a fresh
    /// parse until there is one.
    static func blocks(for text: String, isStreaming: Bool, latest: [MarkdownBlock]?) -> [MarkdownBlock] {
        guard isStreaming else { return MarkdownCache.blocks(for: text) }
        return latest ?? MarkdownBlocks.parse(text)
    }

    /// While the reply grows, parses it again at most once per `MarkdownThrottle.interval`.
    private func refresh() {
        guard isStreaming else {
            pending?.cancel()
            pending = nil
            latest = nil
            return
        }
        guard pending == nil else { return }
        let delay = throttle.delay(at: .now)
        guard delay > .zero else {
            latest = MarkdownBlocks.parse(growing)
            throttle.parsed(at: .now)
            return
        }
        pending = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            pending = nil
            refresh()
        }
    }
}

/// One block: a heading, a list item, a code block or a paragraph, in a quote or not.
private struct MarkdownBlockView: View {
    let block: MarkdownBlock

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if block.isQuote {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.secondary.opacity(0.5))
                    .frame(width: 3)
            }
            if let marker = block.marker {
                Text(marker)
                    .monospacedDigit()
                    .frame(minWidth: 14, alignment: .trailing)
            }
            content
        }
        .padding(.leading, CGFloat(max(block.depth - 1, 0)) * 16)
        .foregroundStyle(block.isQuote ? Color.secondary : Color.primary)
    }

    @ViewBuilder
    private var content: some View {
        switch block.kind {
        case let .heading(level):
            Text(block.content)
                .font(level <= 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline)
        case .code:
            Text(block.content)
                .font(.system(.callout, design: .monospaced))
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 8))
        case .paragraph:
            Text(block.content)
        }
    }
}

/// History's message text and preview, through one-line hooks in ConversationListView.swift
/// (docs/fork/PLAN.md section 11): the agent's Markdown rendered, everyone else's text as written.
struct HistoryMessageText: View {
    /// How much of a message the one-line preview parses; it shows two lines at most.
    static let previewLength = 600

    let message: Message

    var body: some View {
        if message.role == .assistant {
            MarkdownText(text: message.content)
        } else {
            Text(message.content)
        }
    }

    /// The message for a conversation's preview, with the agent's Markdown marks taken out.
    static func preview(_ message: Message) -> String {
        guard message.role == .assistant else { return message.content }
        return MarkdownBlocks.plainText(String(message.content.prefix(previewLength)))
    }
}
