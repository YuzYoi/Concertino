import Darwin
import Foundation
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

enum GroupHostFileChecks {
    private struct Page: Decodable {
        let text: String
        let offset: Int
        let nextOffset: Int
        let hasMore: Bool
    }

    static func run() throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("host-fixture-\(UUID().uuidString)")
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: directory) }
        let root = directory.appendingPathComponent("工程 A")
        let other = directory.appendingPathComponent("工程 B")
        for url in [root, other] { try fm.createDirectory(at: url, withIntermediateDirectories: false) }

        @discardableResult func save(_ name: String, _ value: String) throws -> URL {
            let file = root.appendingPathComponent(name)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(value.utf8).write(to: file)
            return file
        }

        func page(_ name: String, _ posts: [String], offset: Int = 0, limit: Int = 50,
                  roots: [String]? = nil) throws -> Page {
            let data = try GroupHostFile.read(path: name, offset: offset, limit: limit,
                                              posts: posts, roots: roots ?? [root.path])
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            try expect(data.count <= 16_384 && Set(object?.keys.map { $0 } ?? []) == ["text", "offset", "nextOffset", "hasMore"],
                       "A file page contains only bounded text and continuation information")
            return try JSONDecoder().decode(Page.self, from: data)
        }

        func deny(_ name: String, _ posts: [String]? = nil, offset: Int = 0, limit: Int = 50,
                  roots: [String]? = nil) throws {
            do {
                _ = try GroupHostFile.read(path: name, offset: offset, limit: limit,
                                           posts: posts ?? [name], roots: roots ?? [root.path])
            } catch {
                try expect(!String(describing: error).contains(directory.path),
                           "A denied lookup never reveals a project root")
                return
            }
            throw AppCheckFailure("Unexpected file grant for \(name) in \(posts ?? [])")
        }

        let content = "甲👩🏽‍💻e\u{301}\r\n完成"
        let readme = try save("README.md", content)
        let first = try page("README.md", ["先看这里", "文件：README.md，继续。"], limit: 3,
                             roots: [other.path, root.path, root.path + "/"])
        let rest = try page("README.md", ["请读\u{60}README.md\u{60}。"], offset: first.nextOffset)
        try expect(first.text == "甲👩🏽‍💻e\u{301}" && first.offset == 0 && first.nextOffset == 3 && first.hasMore &&
                   first.text + rest.text == content && rest.offset == 3 && rest.nextOffset == content.count && !rest.hasMore,
                   "Unicode paging must preserve combining marks, joined emoji and line breaks")
        for phrase in ["请读取README.md", "只看README.md的内容。", "请读 README.md。", "請讀取README.md",
                       "文件：『README.md』", "Read 'README.md'.", "请看「README.md」后告诉我",
                       "请你先查看README.md里的说明", "帮我看下README.md并总结", "请读取文件 README.md",
                       "Read this file: README.md", "查看本地文件 README.md"] {
            try expect(try page("README.md", [phrase]).text == content, "Exact names also work next to Chinese verbs")
        }
        for word in ["请", "the", "请/the", "请读取README.md"] {
            let decoy = try save(word, "decoy")
            try deny(word, ["请 read the README.md", "请读取README.md", "请/the", "the word “the”"])
            try fm.removeItem(at: decoy)
        }
        try save("LICENSE", "terms")
        try expect(try page("./LICENSE", ["请读 ./LICENSE"]).text == "terms", "Use ./ for an extensionless file")
        try save("A.md", "one")
        try save("B.md", "two")
        let excluding = ["只读 A.md，不要读 B.md"]
        try deny("B.md", excluding)
        try expect(try page("A.md", excluding).text == "one", "A separate negative clause does not revoke A")
        for cancellation in ["算了", "撤回上一条", "不必了", "Cancel.", "Never mind.", "キャンセル", "先暂停一下",
                             "停止", "撤銷", "前一条作废", "不查了", "请忽略上一条", "discard that", "skip it",
                             "先等等", "等一下", "Please forget that.", "Hold off.", "ちょっと待って",
                             "Please disregard my previous message.", "Scratch that.", "取り消して"] {
            try deny("A.md", ["先读 A.md", cancellation])
            try deny("A.md", ["读 A.md，" + cancellation])
            try expect(try page("A.md", ["先读 A.md", cancellation, "请读 A.md"]).text == "one",
                       "A later explicit request may start a new lookup")
        }
        for introduction in ["他说：", "她這樣寫道。", "客户说：", "原文如下：", "请翻译以下内容。", "请解释下面这条消息：",
                             "客户问我：", "客户告诉我：", "他問我：", "客户发来以下内容：", "客戶發來這段文字：",
                             "She asked me:", "He told us:", "They sent me the following message:",
                             "She wrote this.", "Please translate:", "He asked:", "彼はこう言った。", "彼に言われた："] {
            try deny("A.md", [introduction + "\n\n请读 A.md"])
        }
        for correction in ["改成只读 B.md", "不对，我要看 B.md"] {
            let posts = ["先读 A.md", correction]
            try deny("A.md", posts)
            try expect(try page("B.md", posts).text == "two", "Read only the corrected exact file")
        }
        let corrected = ["先读 A.md", "改成 B.md，A.md 不要看"]
        try deny("A.md", corrected)
        try expect(try page("B.md", corrected).text == "two", "Honor a correction within this batch")
        for path in ["A.md", "B.md"] { try deny(path, ["不要读 A.md，B.md"]) }
        let instead = ["Read only B.md instead of A.md"]
        try deny("A.md", instead)
        try expect(try page("B.md", instead).text == "two", "Only the requested side of an exclusion is readable")
        let quotation = ["请看 A.md 的文件内容『read B.md』"]
        try deny("B.md", quotation)
        try save("read B.md", "decoy")
        try deny("read B.md", quotation)
        try expect(try page("A.md", quotation).text == "one", "A quotation cannot grant another file")
        try deny("README.md", ["请读私聊「README.md」"])
        for heading in ["请读私聊：", "网页搜索：", "Read the following chat:", "チャット："] {
            try deny("README.md", [heading + "  \n『README.md』"])
            try deny("README.md", [heading + "\nA.md\nREADME.md"])
        }
        try expect(try page("README.md", ["私聊：\nA.md\n文件：\nREADME.md"]).text == content,
                   "An explicit file section can follow session names")
        try deny("README.md", ["请查会话 “README.md”"])
        try deny("README.md", ["Read the chat titled 'README.md'"])
        try deny("README.md", ["> read README.md"])
        for example in ["这只是个例子『README.md』", "For example “README.md”", "例えば「README.md」",
                        "示例：『README.md』", "示例：README.md", "For example: “README.md”", "引用：\n读 README.md"] {
            try deny("README.md", [example])
        }
        try deny("README.md", ["结论待定。\n    > 示例，读取 README.md。"])
        try deny("README.md", ["这是引用\n~~~\nread README.md\n~~~"])
        try deny("README.md", ["~~~~\n~~~\nread README.md\n~~~~"])
        try save("example.com", "web decoy")
        try deny("example.com", [#"公开搜索 "example.com""#])
        try deny("example.com", [#"Search the web for "example.com""#])
        let separate = ["请查会话「B.md」，另请读文件「README.md」。"]
        try deny("B.md", separate)
        try expect(try page("README.md", separate).text == content, "Only the file clause grants an actual file")
        try save("Notes v1.txt", "report")
        try save("v1.txt", "decoy")
        for prompt in ["请读 Notes v1.txt", "请读Notes v1.txt", "Read Notes v1.txt"] {
            try deny("v1.txt", [prompt])
            try expect(try page("Notes v1.txt", [prompt]).text == "report", "Keep the entire spaced name")
        }
        for retract in ["A.md不要看", "不要读A.md", "改成 B.md", "请勿读取“A.md”", "取消", "别再读了",
                        "Don't read A.md", "Do not open 'A.md'.", "不要看 A.md、B.md。", "请勿读取 ./a.md",
                        "不要读 A.md，A.md 里有私人信息。"] {
            try deny("A.md", ["先读 A.md", retract])
        }
        let spaced = try save("docs/会议 记录.txt", "你好")
        for (name, post) in [(spaced.path, "请阅读“\(spaced.path)”，帮我总结"),
                             (spaced.path, "读取 \(spaced.path)。"),
                             ("docs/会议 记录.txt", "请核对 \u{60}docs/会议 记录.txt\u{60}。"),
                             ("./docs/会议 记录.txt", "请核对「./docs/会议 记录.txt」")] {
            let result = try page(name, [post])
            try expect(result.text == "你好" && !result.hasMore, "Honor the complete path, including spaces")
        }
        try save("empty.txt", "")
        let empty = try page("empty.txt", ["empty.txt"])
        try expect(empty.text.isEmpty && !empty.hasMore && empty.nextOffset == 0, "Empty file is an empty page")

        for post in ["no file", "docs/README.md", "prefixREADME.md", "README.md.bak", "README.md\u{301}",
                     "https://example.invalid/README.md", "读取 \u{60}archive README.md\u{60}", "docs/\u{60}README.md\u{60}",
                     "\(root.path)/another copy README.md", "README.md?token=q", "README.md/other",
                     "[README.md](https://example.invalid/other)", "请读取README.md的副本.md"] {
            try deny("README.md", [post])
        }
        try deny("README.md", [])
        try deny("README.md", ["README.md"], roots: [])
        try deny("README.md", ["README.md"], roots: [""])
        try deny(readme.path, ["README.md"])
        try deny("README.md", offset: -1)
        try deny("README.md", offset: content.count + 1)
        try deny("README.md", limit: 0)
        try deny("README.md", offset: Int.max)
        try Data("different".utf8).write(to: other.appendingPathComponent("README.md"))
        try deny("README.md", roots: [root.path, other.path])
        let exact = try page(readme.path, ["\(readme.path)"], roots: [root.path, other.path])
        try expect(exact.text == content, "An explicit absolute path resolves an ambiguous basename")

        for name in ["../工程 B/README.md", "docs/../README.md", "././README.md", "README.md\u{0}suffix",
                     "README.md\n", "//remote.invalid/share/file", "smb://host.invalid/file", "file://\(readme.path)",
                     "README.md; echo ignored", "$(echo README.md)", "README.*", "~/.ssh/id_rsa"] {
            try deny(name)
        }
        for name in [".env", ".git/config", ".ssh/id_ed25519", "Library/Messages/test.txt", "Library/Keychains/example",
                     "CloudStorage/test.txt", "secrets.txt", "auth.json", "client.key", "key.p12", "run.sh"] {
            try save(name, "ordinary content")
            try deny(name)
        }
        for secret in ["client_secret = demo", #"{"access_token":"test"}"#, "Authorization: Bearer example",
                       "-----BEGIN PRIVATE KEY-----", "url = https://demo:pass@example.invalid/"] {
            try save("notes.txt", "ok\n" + secret)
            try deny("notes.txt", limit: 2)
        }

        let binary = root.appendingPathComponent("raw.txt")
        for data in [Data([65, 0, 66]), Data([0xff, 0x81]), Data(repeating: 65, count: 1_048_577)] {
            try data.write(to: binary)
            try deny("raw.txt")
        }
        try save("long.txt", String(repeating: "📚", count: 6000))
        let long = try page("long.txt", ["long.txt"], limit: Int.max)
        try expect(long.hasMore && long.nextOffset == long.text.count && long.text.utf8.count <= 12_288,
                   "The byte cap applies even for a very large requested limit")
        try save("crlf.txt", String(repeating: "\r\n", count: 4096))
        let lines = try page("crlf.txt", ["crlf.txt"], limit: Int.max)
        try expect(lines.hasMore && lines.nextOffset == lines.text.count, "Account for JSON escaping of CRLF pairs")

        try deny("docs")
        let fifo = root.appendingPathComponent("pipe.txt")
        try expect(mkfifo(fifo.path, 0o600) == 0, "Create a synthetic pipe with no writer")
        try deny("pipe.txt")
        let alias = root.appendingPathComponent("alias.md")
        try fm.createSymbolicLink(at: alias, withDestinationURL: readme)
        try deny("alias.md")
        try fm.removeItem(at: alias)
        try fm.linkItem(at: readme, to: alias)
        try deny("alias.md")
        try deny("README.md")
        let old = root.appendingPathComponent("docs")
        let moved = root.appendingPathComponent("moved")
        try fm.moveItem(at: old, to: moved)
        try fm.createSymbolicLink(at: old, withDestinationURL: moved)
        try deny("docs/会议 记录.txt")
        try deny("会议 记录.txt", roots: [old.path])
    }
}
