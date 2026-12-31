import Foundation
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

enum ConversationReferencesTests {
    static func run() async throws {
        var reader = ResponseAnnotations.Reader()
        func post(_ id: Int, _ text: String, user: Bool = false, images: Int = 0) -> Message {
            var message = Message(id: id, isUser: user, text: text)
            message.annotations = reader.read(text, isUser: user, imageCount: images)
            return message
        }

        let uploads = """
        # Files mentioned by the user:
        ## 案例.pdf: /no-such-directory/案例.pdf
        ## snapshot.png: /no-such-directory/snapshot.png
        Image attachment: true
        ## codex-clipboard-test.png: /no-such-directory/codex-clipboard-test.png
        Image attachment: true
        ## My request:
        See [Inspect layouts](https://github.com/Team-A/App.ui/pull/79).
        """
        let earlier = post(99, uploads, user: true, images: 2)
        let repeated = post(2, uploads, user: true, images: 2)
        let answer = post(3, """
        https://github.com/team-a/app.UI/pull/79
        合入：<https://github.com/Bravo/Repo_2/pull/5>。
        (https://github.com/Bravo/Repo_2/pull/5), https://github.com/T/R/pull/9.
        [notes.txt](/private/notes.txt)
        """)
        let references = ConversationReferences.collect([earlier, repeated, answer])
        try expect(references.sources.map(\.title) == ["案例.pdf", "snapshot.png", "", ""] &&
                   references.sources.map(\.isImage) == [false, true, true, true] &&
                   references.sources.map(\.message.id) == [2, 2, 2, 99] &&
                   references.sources.allSatisfy { $0.url == nil } &&
                   Set(references.sources.map(\.id)).count == 4,
                   "Attachment labels jump to the latest matching post. Separate clipboard images retain separate targets")
        try expect(references.requests.map(\.title) == ["Inspect layouts", "Bravo/Repo_2#5", "T/R#9"] &&
                   references.requests.compactMap { $0.url?.absoluteString.lowercased() } == [
                    "https://github.com/team-a/app.ui/pull/79", "https://github.com/bravo/repo_2/pull/5",
                    "https://github.com/t/r/pull/9"
                   ] && references.requests.allSatisfy { !$0.isImage } &&
                   Set(references.requests.map(\.id)).count == 3,
                   "Prefer a matching link title, collapse case variants and preserve separate repositories and numbers")

        let path = "Team/App/pull/19"
        let link = "https://github.com/" + path
        let rejected = [
            "http://github.com/", "git://github.com/", "https://github.com.invalid/", "https://github.com@elsewhere.invalid/",
            "https://name:secret@github.com/", "https://github.com:443/", "https://gіthub.com/", "https://www.github.com/",
            "https://evil.invalid/?dest=https://github.com/", "javascript:https://github.com/"
        ].map { $0 + path } + [
            link + "?token=secret", link + "/files", link + "#auth", link + "%2Fhost", link + ".invalid", link + "@evil",
            link + "3a", link + "／files", link + "_", link + "\u{200B}", "https://github.com/Team/../pull/3",
            "https://github.com/bad--name/Repo/pull/4", "https://github.com/T/R/pull/0", "https://github.com/T/R/pull/１",
            "https://github.com/T/R/pull/99999999999999999999", "[\(link)](https://elsewhere.invalid)",
            "[wrong](javascript:\(link))", "![image](\(link))", "[invalid](\(link)?token=x)",
            "[See \(link) ](https://example.invalid)", "![photo \(link) ](https://example.invalid)",
            "[fake](javascript: \(link) )", "<!-- \(link) -->", "`\(link)`", "`` \(link) ``",
            "```md\n[code](\(link))\n```", "<script> \(link) </script>", "PR #19", "Team/App#19"
        ]
        let impostors = ConversationReferences.collect([post(4, rejected.joined(separator: "\n"))])
        try expect(impostors.sources.isEmpty && impostors.requests.isEmpty,
                   "Never interpret a pasted path, link label, credential, code sample or lookalike as a request")

        let target = "https://github.com/acme/app/pull/23"
        for label in ["#9 wrong", "acme/app#9", "other/other#23", "PR 90", "PR9", "Compare #23 with #9"] {
            let rows = ConversationReferences.collect([post(8, "[\(label)](\(target))")]).requests
            try expect(rows.map(\.title) == ["acme/app#23"] && rows.first?.url?.absoluteString == target,
                       "An unrelated number must never become the visible title of another request")
        }
        let real = "[Layout #23](\(target))"
        let examples = [
            "    \(link)", "\t[example](\(link))", "> ```md\n> \(link)\n> ```",
            "> > ~~~\n> > [example](\(link))\n> > ~~~~", "Use `example\n\(link)\nend`",
            "Use ``example\n[example](\(link))\nend``", "```\n\(link)\n````",
            "````\n```\n\(link)\n````"
        ]
        for example in examples {
            let rows = ConversationReferences.collect([post(9, example + "\n\n" + real)]).requests
            try expect(rows.map(\.title) == ["Layout #23"] && rows.first?.url?.absoluteString == target,
                       "Skip code examples without swallowing the next valid request: \(example)")
        }
        let middle = ConversationReferences.collect([post(10, "Standalone `\n\n" + real + "\n\nA new `paragraph`")])
        try expect(middle.requests.count == 1, "Unmatched inline backticks must not hide requests in other paragraphs")

        let quoted = post(5, """
        # Response annotations:
        <response-annotations>
        [{"text":"\(link)"}]
        </response-annotations>
        ## My request:
        Discuss the quotation.
        """, user: true)
        let status = post(6, "::browser-complete{title=\"\(link)\"}")
        let actual = post(7, "[修复](<HTTPS://GITHUB.COM/t/r/pull/7> \"Layout\")")
        let visible = ConversationReferences.collect([quoted, status, actual])
        try expect(visible.requests.map(\.title) == ["修复"] && visible.requests.first?.message.id == 7 &&
                   visible.requests.first?.url?.absoluteString == "https://github.com/t/r/pull/7",
                   "Use only visible message bodies, excluding quotation metadata and browser status titles")

        let many = (1...115).map { post($0, "https://github.com/Test/App/pull/\($0)") }
        let large = post(116, String(repeating: " ", count: 256 * 1024) + link + "?secret=x")
        let recent = ConversationReferences.collect([earlier] + many + [large])
        try expect(recent.requests.count == 100 && recent.requests.first?.message.id == 115 &&
                   recent.requests.last?.message.id == 16 && recent.sources.count == 3,
                   "Prefer recent requests under load, without losing older attachments or accepting URL prefixes")

        let other = ConversationReferences.collect([post(3, "No attachments or requests")])
        try expect(other.sources.isEmpty && other.requests.isEmpty,
                   "Collecting another transcript with reused local message IDs must not reuse any references")
        let cancelled = await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return ConversationReferences.collect([earlier, answer])
        }.value
        try expect(cancelled.sources.isEmpty && cancelled.requests.isEmpty,
                   "Cancelling a transcript read must not deliver stale sidebar destinations")
    }
}
