// OpenVision OC - SpeechSplitterTests.swift
// Sentence splitting for speech (docs/fork/PLAN.md sections 7 and 12; docs/fork/DECISIONS.md 46,
// 53 and 57): abbreviations, decimals, times, rupee amounts and list items don't split mid-sentence;
// code blocks and URLs are skipped; fed the reply's whole text each time it changes, the splitter
// never speaks anything twice, not after the empty replace before every final, and never the
// gateway's abort notice. Streaming a reply character by character gives what one final gives.

import OVCore
import Testing

struct SpeechSplitterTests {
    /// One text from the chat stream, and the sentences it should hand to the speaker.
    struct Feed: Sendable {
        let text: String
        let isFinal: Bool
        let spoken: [String]

        static func delta(_ text: String, _ spoken: [String] = []) -> Feed {
            Feed(text: text, isFinal: false, spoken: spoken)
        }

        static func final(_ text: String, _ spoken: [String] = []) -> Feed {
            Feed(text: text, isFinal: true, spoken: spoken)
        }
    }

    struct Row: Sendable, CustomTestStringConvertible {
        let name: String
        let feeds: [Feed]

        var testDescription: String {
            name
        }
    }

    static let notice = "\u{2699}\u{FE0F} Agent was aborted."

    static let rows: [Row] = [
        Row(name: "Tables, images, underscores and tags aren't read out", feeds: [
            .final(
                "| Task | Due |\n| --- | --- |\n| Review | Friday |\n![chart](https://example.com/a.png)\nThis is _very_ due_date_x<br>[Guide](https://example.com \"Title\") now.",
                ["Task, Due", "Review, Friday", "This is very due_date_x Guide now."]
            )
        ]),
        Row(name: "Sentences stream as they finish; a full stop at the end of the text waits", feeds: [
            .delta("Sure"),
            .delta("Sure."),
            .delta("Sure. The", ["Sure."]),
            .delta("Sure. The meeting is at 9.30 tomorrow."),
            .final("Sure. The meeting is at 9.30 tomorrow.", ["The meeting is at 9.30 tomorrow."])
        ]),
        Row(name: "A decimal doesn't split while it streams", feeds: [
            .delta("It takes 4."),
            .delta("It takes 4.5 hours. Then", ["It takes 4.5 hours."]),
            .final("It takes 4.5 hours. Then rest.", ["Then rest."])
        ]),
        Row(name: "Abbreviations don't end sentences", feeds: [
            .final(
                "Dr. Rao said e.g. rest. Mr. Shah agreed, i.e. fully. See Prof. Iyer vs. Rs. 500 approx. today.",
                ["Dr. Rao said e.g. rest.", "Mr. Shah agreed, i.e. fully.", "See Prof. Iyer vs. Rs. 500 approx. today."]
            )
        ]),
        Row(name: "\"etc.\", \"a.m.\" and \"p.m.\" end a sentence only before a capital", feeds: [
            .delta("Bring pens, paper etc. "),
            .delta("Bring pens, paper etc. and snacks. Meet at 9 a.m. ", ["Bring pens, paper etc. and snacks."]),
            .delta("Bring pens, paper etc. and snacks. Meet at 9 a.m. Then", ["Meet at 9 a.m."]),
            .final(
                "Bring pens, paper etc. and snacks. Meet at 9 a.m. Then lunch at 1 p.m. sharp.",
                ["Then lunch at 1 p.m. sharp."]
            )
        ]),
        Row(name: "Rupee amounts and times stay whole", feeds: [
            .delta("Your bill is \u{20B9}8,"),
            .delta("Your bill is \u{20B9}8,700. The", ["Your bill is \u{20B9}8,700."]),
            .final("Your bill is \u{20B9}8,700. The train leaves at 9.30.", ["The train leaves at 9.30."])
        ]),
        Row(name: "Initials don't end sentences", feeds: [
            .final("J. K. Rowling wrote it. Done.", ["J. K. Rowling wrote it.", "Done."])
        ]),
        Row(name: "A numbered list: each item is one sentence, its number kept", feeds: [
            .final(
                "Three things:\n1. Buy milk.\n2. Call Ravi\n3. Pay \u{20B9}500",
                ["Three things:", "1. Buy milk.", "2. Call Ravi", "3. Pay \u{20B9}500"]
            )
        ]),
        Row(name: "Bullets, headings, quotes, emphasis and backticks are dropped", feeds: [
            .final(
                "**Today:**\n- Gym at 7\n* Standup at 10\n## Notes\n> Remember the `deploy`.",
                ["Today:", "Gym at 7", "Standup at 10", "Notes", "Remember the deploy."]
            )
        ]),
        Row(name: "A code block is skipped, and waits while it is open", feeds: [
            .delta("Run this:\n```bash\nls -la. rm x. ", ["Run this:"]),
            .delta("Run this:\n```bash\nls -la. rm x.\n``"),
            .delta("Run this:\n```bash\nls -la. rm x.\n```\nThen restart. And", ["Then restart."]),
            .final("Run this:\n```bash\nls -la. rm x.\n```\nThen restart. And wait.", ["And wait."])
        ]),
        Row(name: "A code block still open at the final is skipped", feeds: [
            .final("Here:\n```\nprint(1). done.", ["Here:"])
        ]),
        Row(name: "A tilde fence is a code block too", feeds: [
            .final("A:\n~~~\nx. y.\n~~~\nB.", ["A:", "B."])
        ]),
        Row(name: "URLs are removed and links read as their text", feeds: [
            .final(
                "See https://example.com/a.b?c=d for more. Or [the docs](https://x.y/z). "
                    + "Go to https://example.com. www.foo.com",
                ["See for more.", "Or the docs.", "Go to."]
            )
        ]),
        Row(name: "Quotes, exclamations, questions and ellipses", feeds: [
            .final(
                "He said \"stop.\" Then left! Why? Well\u{2026} I think so. Hmm...",
                ["He said \"stop.\"", "Then left!", "Why?", "Well\u{2026}", "I think so.", "Hmm..."]
            )
        ]),
        Row(name: "Line breaks end sentences without punctuation; empty lines and rules say nothing", feeds: [
            .final("Line one\n\n---\nLine two\r\n***\n", ["Line one", "Line two"])
        ]),
        Row(name: "Full-width terminators end sentences with no space after them", feeds: [
            .delta("\u{597D}\u{7684}\u{3002}"),
            .delta("\u{597D}\u{7684}\u{3002}\u{660E}", ["\u{597D}\u{7684}\u{3002}"]),
            .final("\u{597D}\u{7684}\u{3002}\u{660E}\u{5929}\u{89C1}\u{3002}", ["\u{660E}\u{5929}\u{89C1}\u{3002}"])
        ]),
        Row(name: "The empty replace before the final isn't new text; the final continues", feeds: [
            .delta("Hello there. How", ["Hello there."]),
            .delta(""),
            .final("Hello there. How are you?", ["How are you?"])
        ]),
        Row(name: "A retraction adds nothing; the text that grows again continues", feeds: [
            .delta("One. Two. Thr", ["One.", "Two."]),
            .delta("One. Tw"),
            .delta("One. Two. Three. Four", ["Three."]),
            .final("One. Two. Three. Four.", ["Four."])
        ]),
        Row(name: "A text that no longer starts with what was spoken adds nothing, nor does its final", feeds: [
            .delta("First point. Second", ["First point."]),
            .delta("Actually, let me rephrase. New"),
            .final("Actually, let me rephrase. New answer.")
        ]),
        Row(name: "Nothing after the final", feeds: [
            .final("Done.", ["Done."]),
            .final("Done. More."),
            .delta("Done. More. Again. ")
        ]),
        Row(name: "The abort notice as a final is never spoken", feeds: [
            .final(notice)
        ]),
        Row(name: "The abort notice streamed, retracted and final is never spoken", feeds: [
            .delta("\u{2699}"),
            .delta("\u{2699}\u{FE0F} Agent was"),
            .delta(notice),
            .delta(""),
            .final(notice)
        ]),
        Row(name: "The abort notice with the gateway's suffix is never spoken", feeds: [
            .final(notice + " Stopped 2 sub-agents.")
        ]),
        Row(name: "A reply that starts like the notice but isn't it is spoken", feeds: [
            .delta("\u{2699}\u{FE0F} "),
            .delta("\u{2699}\u{FE0F} Settings saved. Next", ["\u{2699}\u{FE0F} Settings saved."]),
            .final("\u{2699}\u{FE0F} Settings saved. Next step.", ["Next step."])
        ]),
        Row(name: "A short final that is only the notice's start is spoken", feeds: [
            .final("\u{2699}\u{FE0F} Agent", ["\u{2699}\u{FE0F} Agent"])
        ])
    ]

    @Test("Splitting a streamed reply", arguments: rows)
    func splitting(row: Row) {
        var splitter = SpeechSplitter()
        for (index, feed) in row.feeds.enumerated() {
            let spoken = splitter.update(feed.text, isFinal: feed.isFinal)
            #expect(spoken == feed.spoken, "feed \(index): \"\(feed.text)\"")
        }
    }

    /// Every final text in the table, plus the notice and longer replies.
    static let replies: [String] = rows.compactMap { $0.feeds.last { $0.isFinal }?.text } + [
        "Okay.\n\nHere's the plan for today:\n1. Gym at 7 a.m. with Arjun.\n2. Standup at 10.\n- Lunch\n\n"
            + "```swift\nlet x = 4.5\n```\nAnd that's it, e.g. nothing else. Total: \u{20B9}1,200.50 approx. Bye!",
        "Wait... what? \"Really?!\" (Yes.) See [the map](https://maps.example/x?y=1.2). Fine.",
        "   Leading spaces. Trailing spaces.   "
    ]

    @Test("Every prefix of a reply, then its final, speaks what one final speaks", arguments: replies)
    func streamingGivesTheSameSentences(reply: String) {
        var whole = SpeechSplitter()
        let expected = whole.update(reply, isFinal: true)
        var streamed = SpeechSplitter()
        var spoken: [String] = []
        let scalars = Array(reply.unicodeScalars)
        for count in 0..<scalars.count {
            var prefix = String.UnicodeScalarView()
            prefix.append(contentsOf: scalars[..<count])
            spoken += streamed.update(String(prefix), isFinal: false)
        }
        spoken += streamed.update(reply, isFinal: true)
        #expect(spoken == expected)
    }

    @Test("What is consumed is always the start of the reply, and the final consumes it all")
    func consumed() {
        var splitter = SpeechSplitter()
        _ = splitter.update("One. Two", isFinal: false)
        #expect(splitter.consumed == "One.")
        #expect(!splitter.isFinished)
        _ = splitter.update("One. Two.", isFinal: true)
        #expect(splitter.consumed == "One. Two.")
        #expect(splitter.isFinished)
    }
}
