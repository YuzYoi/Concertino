import Darwin
import Foundation
import SQLite3
#if !CONCERTINO_PORTABLE_TEST
import XCTest
@testable import ConcertinoCore
#endif

private struct CheckFailed: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

private func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw CheckFailed(message) }
}

private func database(_ file: URL, _ sql: String) throws {
    var handle: OpaquePointer?
    guard sqlite3_open(file.path, &handle) == SQLITE_OK else { throw CheckFailed("fixture database") }
    defer { sqlite3_close(handle) }
    guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
        throw CheckFailed(String(cString: sqlite3_errmsg(handle)))
    }
}

private func varint(_ value: Int) -> Data {
    var n = value, bytes = Data()
    while n > 127 { bytes.append(UInt8(n & 127) | 128); n >>= 7 }
    bytes.append(UInt8(n))
    return bytes
}
private func integer(_ tag: Int, _ n: Int) -> Data { varint(tag * 8) + varint(n) }
private func field(_ tag: Int, _ bytes: Data) -> Data { varint(tag * 8 + 2) + varint(bytes.count) + bytes }
private func string(_ tag: Int, _ text: String) -> Data { field(tag, Data(text.utf8)) }
private func blob(_ data: Data) -> String { "X'" + data.map { String(format: "%02x", $0) }.joined() + "'" }
private func sqlString(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "''") + "'" }

private final class NetworkFixture: URLProtocol {
    private static let lock = NSLock()
    private static var attempts: [URL: Int] = [:]
    private static func nextAttempt(_ url: URL) -> Int {
        lock.lock()
        defer { lock.unlock() }
        attempts[url, default: 0] += 1
        return attempts[url]!
    }
    static func takeCount(_ url: URL) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return attempts.removeValue(forKey: url) ?? 0
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let host = url.host ?? ""
        let ipv4 = #"{"ip":"192.0.2.10","asn":64496,"country":"Example"}"#
        // The IPv6 provider returns a wrong-family answer, forcing the IPv6-only fallback.
        let payload = host == "api6.ipify.org" ? #"{"ip":"2001:db8::1"}"# : ipv4
        let status: Int
        if host == "warmup.test", request.httpMethod == "HEAD" {
            let attempt = Self.nextAttempt(url)
            if url.path.hasPrefix("/timeout/"), attempt == 3 {
                client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
                return
            }
            if url.path.hasPrefix("/refused/"), attempt == 4 { status = 429 }
            else if url.path.hasPrefix("/median/") {
                // The median is the first timed request (201), not the initial warm-up (204) or last sample.
                let samples = [(0.40, 204), (0.14, 201), (0.01, 202), (0.29, 203)]
                let sample = samples[min(attempt - 1, samples.count - 1)]
                Thread.sleep(forTimeInterval: sample.0)
                status = sample.1
            } else { status = 200 }
        } else { status = request.httpMethod == "HEAD" ? 403 : 200 }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private class QualityFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let payload: String
        switch url.host {
        case "rdap.org":
            payload = #"{"objectClassName":"ip network","name":"EXAMPLE-HOSTING","country":"SG","startAddress":"192.0.2.0","endAddress":"192.0.2.255"}"#
        case "ipinfo.io":
            let ip = url.pathComponents[1]
            payload = #"{"ip":"\#(ip)","city":"Tokyo","country":"JP","anycast":\#(ip == "192.0.2.9")}"#
        case "stat.ripe.net":
            let ip = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "resource" }?.value ?? ""
            if url.path.contains("/network-info/") {
                let asns: [String]
                switch ip {
                case "192.0.2.8": asns = ["64496", "64497", "64496"]
                case "192.0.2.10": asns = ["64498"]
                case "192.0.2.11": asns = ["64499"]
                default: asns = ["64496"]
                }
                payload = #"{"data":{"prefix":"192.0.2.0/24","asns":\#(asns)}}"#
            } else if url.path.contains("/rpki-validation/") {
                let status = ["64496": "valid", "64497": "invalid_asn", "64498": "unknown"][ip] ?? "valid"
                let prefix = ip == "64499" ? "192.0.0.0/16" : "192.0.2.0/24"
                payload = #"{"data":{"resource":"\#(ip)","prefix":"\#(prefix)","status":"\#(status)"}}"#
            } else if url.path.contains("/rir/") {
                let time = ISO8601DateFormatter().string(from: Date())
                payload = #"{"data":{"latest":"\#(time)","rirs":[{"resource":"192.0.2.0/24","country":"SG","status":"ALLOCATED","last_time":"\#(time)"}]}}"#
            } else {
                payload = #"{"data":{"located_resources":[{"resource":"\#(ip)/32","unknown_percentage":0,"locations":[{"country":"JP","covered_percentage":100}]}]}}"#
            }
        case "ip-ranges.amazonaws.com":
            payload = #"{"prefixes":[{"service":"EC2","ip_prefix":"198.51.100.0/24"}]}"#
        case "www.gstatic.com":
            payload = #"{"prefixes":[{"service":"Google Cloud","ipv4Prefix":"203.0.113.0/24"}]}"#
        case "isc.sans.edu":
            let ip = url.lastPathComponent
            payload = ip == "192.0.2.8" ? "{}" : #"{"ip":{"number":"\#(ip)","count":null,"maxdate":null}}"#
        case "raw.githubusercontent.com":
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
            payload = "# IPsum Threat Intelligence Feed\n# Last update: " + formatter.string(from: Date()) + "\n192.0.2.6\t2\n"
        case "www.spamhaus.org":
            let range = url.lastPathComponent == "drop_v6.json" ? "2001:db8:1::/48" : "192.0.2.128/25"
            payload = "{\"cidr\":\"\(range)\"}\n{\"type\":\"metadata\",\"timestamp\":\(Int(Date().timeIntervalSince1970)),\"records\":1}\n"
        default: payload = ""
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class RecoveringDropFixture: QualityFixture {
    private static let lock = NSLock()
    private static var requests = 0

    static func takeCount() -> Int {
        lock.lock()
        defer { requests = 0; lock.unlock() }
        return requests
    }

    override func startLoading() {
        guard request.url?.host == "www.spamhaus.org" else { return super.startLoading() }
        Self.lock.lock()
        Self.requests += 1
        let attempt = Self.requests
        Self.lock.unlock()
        if attempt == 3 { return super.startLoading() }
        let response = HTTPURLResponse(url: request.url!, statusCode: attempt == 2 ? 200 : 503,
                                       httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("invalid feed".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private enum LibraryChecks {
    private static func responseAnnotations(in session: Session) async throws {
        let request = """
        # Response annotations:
        Instructions for the client
        <response-annotations>
        [{"id":"a","text":"Keep the selected row","annotation":"保留高亮","source":{"messageId":"private-id"}},{"id":"b","text":"Open **Atlas**"}]
        </response-annotations>

        ## My request:
        切换窗口时保持位置。
        """
        let reply = #":codex-annotation{index="2" id="b"} Updated. :codex-annotation{index="1"}"#
        let saved = try [request, reply].enumerated().map { index, text in
            let json = try JSONSerialization.data(withJSONObject: [
                "type": "response_item", "payload": ["type": "message", "role": index == 0 ? "user" : "assistant",
                    "content": [["type": index == 0 ? "input_text" : "output_text", "text": text]]]
            ])
            return String(decoding: json, as: UTF8.self)
        }.joined(separator: "\n")
        try Data(saved.utf8).write(to: session.sourceFile)
        let messages = try TranscriptSnapshot.load(session).messages
        try check(messages.map(\.text) == [request, reply] && messages.map(\.id) == [0, 1],
                  "Retain the original messages and offsets for source verification")
        try check(messages[0].bodyText == "切换窗口时保持位置。" &&
                  messages[0].displayText == "Keep the selected row\n\n保留高亮\n\nOpen **Atlas**\n\n切换窗口时保持位置。" &&
                  messages[1].bodyText == "Updated." && messages[1].annotations?.references.map(\.number) == [2, 1],
                  "Display selections and comments in order, including citations without IDs")
        let index = MessageIndex()
        let results = try await index.search(MessageQuery("保留高亮"), sessions: [session])
        let hidden = try await index.search(MessageQuery("private-id"), sessions: [session])
        try check(results.matches.count == 1 && results.matches[0].excerpt.contains("保留高亮") &&
                  !results.matches[0].excerpt.contains("annotation") && hidden.matches.isEmpty &&
                  results.matches[0].address.messageID(in: messages, sessionID: session.id) == 0,
                  "Search visible annotations and jump to the unmodified source")
        var reader = ResponseAnnotations.Reader()
        let only = request.replacingOccurrences(of: "切换窗口时保持位置。", with: "")
        try check(reader.read(only, isUser: true)?.plainText.contains("保留高亮") == true,
                  "A comment without a separate request remains visible")
        let sample = #":codex-annotation{index="1"}"#
        try check(reader.read(sample, isUser: false)?.plainText == "Keep the selected row" &&
                  reader.read("    code\n\nA \(sample) B", isUser: false)?.body == "    code\n\nA B",
                  "Citation-only replies remain readable and citations do not change Markdown indentation")
        _ = reader.read("Another question", isUser: true)
        try check(reader.read(sample, isUser: false)?.plainText == "〔1〕",
                  "A missing original should not produce a blank or refer to another question")
        let delayed = reader.read(reply, isUser: false)
        try check(delayed?.references.map(\.text) == ["Open **Atlas**"],
                  "Only an exact ID can link an older selection across user messages")
        let malformed = request.replacingOccurrences(of: "</response-annotations>", with: "")
        let tick = String(UnicodeScalar(96))
        let fence = String(repeating: tick, count: 3)
        try check(reader.read(malformed, isUser: true) == nil && reader.read(sample, isUser: true) == nil &&
                  reader.read(tick + sample + tick, isUser: false) == nil &&
                  reader.read(fence + "txt\n" + sample + "\n" + fence, isUser: false) == nil,
                  "Do not swallow incomplete records or rewrite code samples")

        let footer = """
        <oai-mem-citation>
        <citation_entries>
        MEMORY.md:12-14|note=[private citation]
        </citation_entries>
        <rollout_ids>
        local-reference
        </rollout_ids>
        </oai-mem-citation>
        """
        _ = reader.read(request, isUser: true)
        for gap in ["", "\n", "\r\n\r\n"] {
            let result = reader.read(reply + gap + footer + "\n", isUser: false)
            try check(result?.plainText == "Updated." && result?.references.map(\.number) == [2, 1],
                      "Strip the memory footer with or without a preceding line break, keeping quoted references")
        }
        try check(reader.read(footer, isUser: true) == nil &&
                  reader.read("Example\n" + fence + "\n" + footer + "\n" + fence, isUser: false) == nil &&
                  reader.read(footer + "\nMore text", isUser: false) == nil &&
                  reader.read(String(footer.dropLast()), isUser: false) == nil,
                  "Keep literal, incomplete and user-provided markup intact")
        let browser = #"::browser-complete{title="Checked \"Preview\" in Safari"}"#
        let title = #"Checked "Preview" in Safari"#
        let note = reader.read(browser + "\n" + footer, isUser: false)
        try check(note?.isBrowserStatus == true && note?.plainText == title && note?.body == title,
                  "A standalone browser result displays and copies only its unescaped title")
        for literal in [fence + "\n" + browser + "\n" + fence, "    " + browser, browser + "\nNext",
                        String(browser.dropLast()), #"::browser-complete{title=""}"#,
                        #"::browser-complete{title="Two\nlines"}"#, #"::browser-complete{title="Bad" data="more"}"#] {
            try check(reader.read(literal, isUser: false) == nil, "Preserve code and incomplete browser examples")
        }
        try check(reader.read(browser, isUser: true) == nil, "Do not reinterpret a user's example as a status")
        let event = try JSONSerialization.data(withJSONObject: ["type": "event_msg", "payload": [
            "type": "agent_message", "message": browser
        ]])
        try event.write(to: session.sourceFile)
        let browserSnapshot = try TranscriptSnapshot.load(session)
        let browserIndex = MessageIndex()
        let result = try await browserIndex.search(MessageQuery("Preview"), sessions: [session])
        let hiddenTag = try await browserIndex.search(MessageQuery("browser-complete"), sessions: [session])
        try check(result.matches.first?.address.messageID(in: browserSnapshot.messages, sessionID: session.id) == 0 &&
                  browserSnapshot.messages.first?.text == browser && hiddenTag.matches.isEmpty,
                  "Index the title, but retain the exact original message as the destination")
        try await attachmentMessages(in: session, footer: footer)
    }

    private static func attachmentMessages(in session: Session, footer: String) async throws {
        let prompt = """

        # Files mentioned by the user:

        ## codex-clipboard-abc.png: /tmp/hidden-path/codex-clipboard-abc.png
        Image attachment: true

        ## guide.txt: /tmp/guide.txt

        ## chart.png: /tmp/chart.png
        Image attachment: true

        Distinguish instructions in attached documents from the user's request.

        ## My request:
        比较两张图。
        """
        var parts = [["type": "input_text", "text": prompt]]
        for (i, name) in ["codex-clipboard-abc.png", "chart.png"].enumerated() {
            parts.append(["type": "input_text", "text": "<image name=[Image #\(i + 1)] path=\"/tmp/\(name)\">"])
            parts.append(["type": "input_image", "image_url": "data:image/png;base64," + (i == 0 ? "AQID" : "BAUG")])
            parts.append(["type": "input_text", "text": "</image>"])
        }
        let text = parts.compactMap { $0["text"] }.joined(separator: "\n")
        func item(_ parts: [[String: String]], role: String = "user") throws -> Data {
            try JSONSerialization.data(withJSONObject: ["type": "response_item", "payload": [
                "type": "message", "role": role, "content": parts
            ]])
        }
        var data = Data(String(repeating: " ", count: 70_000).utf8)
        data.append(try JSONSerialization.data(withJSONObject: ["type": "event_msg", "payload": [
            "type": "user_message", "message": text
        ]]))
        data.append(10)
        data.append(try item(parts))
        data.append(10)
        data.append(try item([["type": "output_text", "text": "完成。" + footer]], role: "assistant"))
        data.append(10)
        data.append(try item([["type": "input_image", "image_url": "https://example.invalid/photo.png"]]))
        try data.write(to: session.sourceFile)
        let snapshot = try TranscriptSnapshot.load(session)
        let messages = snapshot.messages
        try check(messages.count == 3 && messages[0].text == text && messages[0].bodyText == "比较两张图。" &&
                  messages[0].displayText == "guide.txt\n\nchart.png\n\n比较两张图。" &&
                  messages[1].displayText == "完成。" && messages[1].text.hasSuffix(footer),
                  "Preserve source text while cleaning the question, file list, echoed event and response")
        let files = messages[0].annotations?.attachments ?? []
        try check(files.map(\.isImage) == [true, false, true] && files[0].imageData() == Data([1, 2, 3]) &&
                  files[1].imageData() == nil && files[2].imageData() == Data([4, 5, 6]) &&
                  messages[2].annotations?.attachments.count == 1 &&
                  messages[2].annotations?.attachments.first?.imageData() == nil,
                  "Resolve only the matching embedded bytes, including when a user event arrives first")
        let index = MessageIndex()
        let matches = try await index.search(MessageQuery("比较两张图"), sessions: [session])
        let hidden = try await index.search(MessageQuery("hidden-path"), sessions: [session])
        let internalID = try await index.search(MessageQuery("local-reference"), sessions: [session])
        try check(matches.matches.first?.address.messageID(in: messages, sessionID: session.id) == 0 &&
                  hidden.matches.isEmpty && internalID.matches.isEmpty,
                  "Search visible text only, with links back to the exact source message")
        try Data("replaced".utf8).write(to: session.sourceFile)
        try check(files[0].imageData() == nil, "Never use an old reference after a transcript is rewritten")

        var echo = try item(parts.filter { $0["type"] != "input_image" })
        echo.append(10)
        echo.append(try JSONSerialization.data(withJSONObject: ["type": "event_msg", "payload": [
            "type": "user_message", "message": text, "images": parts.compactMap { $0["image_url"] }
        ]]))
        try echo.write(to: session.sourceFile)
        let restored = try TranscriptSnapshot.load(session).messages
        try check(restored.count == 1 && restored.first?.bodyText == "比较两张图。" &&
                  restored.first?.annotations?.attachments.last?.imageData() == Data([4, 5, 6]),
                  "Prefer an echo carrying image data over a response with filenames alone")
    }

    static func messageSearchAndNotes() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let path = "/tmp/Alpha"
        func session(_ agent: Agent) -> Session {
            Session(agent: agent, uuid: UUID().uuidString, title: "Fixture", roots: [path], updated: date, archived: false,
                    isChild: false, isSideChat: false, projectID: nil, sourceFile: dir.appendingPathComponent(agent.rawValue))
        }
        let left = session(.codex), right = session(.antigravity)
        try await responseAnnotations(in: left)
        let transcript = """
        {"type":"event_msg","timestamp":"2023-11-14T22:13:20.000Z","payload":{"type":"user_message","message":"TUN 指纹 /Sources/Ｐroxy.swift"}}
        {"type":"response_item","payload":{"type":"function_call_output","output":"private tool text"}}
        {"type":"event_msg","payload":{"type":"agent_message","message":"指纹 \\n TUN"}}
        """
        try Data(transcript.utf8).write(to: left.sourceFile)
        let when = field(8, integer(1, 1_700_000_001))
        let question = field(19, string(1, "TUN 指纹 🔍"))
        let answer = field(20, string(8, "指纹 TUN completed"))
        try database(right.sourceFile, """
            CREATE TABLE steps(idx INTEGER, step_payload BLOB, metadata BLOB);
            INSERT INTO steps VALUES (2,\(blob(question)),\(blob(when))),(9,\(blob(answer)),\(blob(when)));
            """)
        let index = MessageIndex()
        let both = [left, right]
        var library = Library()
        var standalone = session(.codex)
        standalone.isProjectless = true
        let enabled = Set(Agent.allCases)
        library.projects = [Project(path: path, agents: enabled, sessions: both)]
        library.sessions = both + [standalone, session(.antigravity)]
        let wholeLibrary = try library.messageSessions(project: nil, agent: nil, enabled: enabled)
        let one = try library.messageSessions(project: path, agent: .antigravity, enabled: enabled)
        let isolated = try library.messageSessions(project: "", agent: nil, enabled: enabled)
        let blockedAgent = try library.messageSessions(project: nil, agent: .codex, enabled: [.antigravity])
        try check(wholeLibrary.map(\.id) == [left.id, right.id, standalone.id] && one.map(\.id) == [right.id]
                  && isolated.map(\.id) == [standalone.id] && blockedAgent.isEmpty && library.searchSessions("").isEmpty,
                  "Search scopes must include visible sessions, exclude disabled and unassigned ones, and leave sidebar queries independent")
        library.sessions = both
        let result = try await index.search(MessageQuery("指纹 tun"), sessions:
            library.messageSessions(project: nil, agent: nil, enabled: enabled))
        try check(result.matches.map(\.address.step) == [1, 0, 9, 2] && !result.more, "Search both clients and roles")
        let filtered = try await index.search(MessageQuery("TUN", since: date.addingTimeInterval(1), authorIsUser: true), sessions: both)
        try check(filtered.matches.map(\.address.step) == [2], "Only matching dated messages")
        let files = try await index.search(MessageQuery("/sources/Proxy.swift"), sessions: both)
        let hidden = try await index.search(MessageQuery("private tool"), sessions: both)
        let page = try await index.search(MessageQuery("TUN"), sessions: both, limit: 2)
        let next = try await index.search(MessageQuery("TUN"), sessions: both, limit: 4)
        let narrowed = try await index.search(MessageQuery("TUN 指纹", authorIsUser: true), sessions: both)
        let restored = try await index.search(MessageQuery("TUN"), sessions: both)
        let singlePage = try await index.search(MessageQuery("TUN"), sessions: both, limit: 1)
        let fullPage = try await index.search(MessageQuery("TUN"), sessions: both)
        try check(next.matches.count == 4 && !next.more && narrowed.matches.map(\.address.step) == [0, 2]
                  && restored.matches.count == 4 && singlePage.more && fullPage.matches.count == 4,
                  "Paging and narrower filters never cache partial matches or discard later results")
        let reads = await index.reads
        try check(reads == 2 && files.matches.count == 1 && hidden.matches.isEmpty && page.more && page.matches.count == 2,
                  "Unicode paths, private outputs, bounded search and reuse")
        let first = result.matches[1].address
        let before = try LocalIndex.messages(for: left)
        try check(first.messageID(in: before, sessionID: left.id) == 0 && first.messageID(in: before, sessionID: right.id) == nil,
                  "A search must reopen only the source session")
        let duplicate = Message(id: 17, isUser: true, text: before[0].text)
        try check(first.messageID(in: [duplicate, duplicate], sessionID: left.id) == nil &&
                  first.messageID(in: [Message(id: 0, isUser: false, text: before[0].text)], sessionID: left.id) == nil,
                  "No ambiguous or swapped-role fallback")
        try Data(transcript.replacingOccurrences(of: "指纹", with: "授权").utf8).write(to: left.sourceFile, options: .atomic)
        let updated = try await index.search(MessageQuery("授权"), sessions: both)
        let rereads = await index.reads
        try check(updated.matches.count == 2 && rereads == 3, "Reindex only changed sources")
        try FileManager.default.removeItem(at: left.sourceFile)
        let unavailable = try await index.search(MessageQuery("授权"), sessions: both)
        try check(unavailable.unavailable == 1 && unavailable.matches.isEmpty, "Never show deleted cached content")
        let disabled = MessageIndex(byteLimit: 0)
        for _ in 0..<2 { _ = try await disabled.search(MessageQuery("TUN"), sessions: [right]) }
        let count = await disabled.reads
        try check(count == 2, "Respect the memory limit")
        let cancelled = Task { try await index.search(MessageQuery("TUN"), sessions: Array(repeating: right, count: 500)) }
        cancelled.cancel()
        do { _ = try await cancelled.value; throw CheckFailed("Cancelled search completed") } catch is CancellationError {}

        let original = try ProjectNotebook.load(project: path, root: dir)
        var note = ProjectNote(session: left, message: before[0], text: "First decision", kind: .decision)
        let saved = try original.saving(.save(note), root: dir)
        let all = Set(Agent.allCases)
        try check(saved.draft(for: .codex, enabled: all, sourceIDs: [left.id]).isEmpty, "No implicit sharing")
        note.recipients = [.antigravity]
        let approved = try saved.saving(.save(note), root: dir)
        try check(approved.draft(for: .antigravity, enabled: all, sourceIDs: [left.id]).count == 1 &&
                  approved.draft(for: .antigravity, enabled: all, sourceIDs: [right.id]).isEmpty &&
                  approved.draft(for: .codex, enabled: all, sourceIDs: [left.id]).isEmpty &&
                  approved.visible(to: [.antigravity]).isEmpty, "Scope draft access by project, source and recipient")
        let revision = ProjectNote(session: right, text: "New decision", kind: .decision)
        let revised = try approved.saving(.save(revision, replaces: note.id), root: dir)
        var editing = note
        editing.text = "Keep this unfinished edit"
        let otherChange = try approved.applying(.commit(result: "weekly", revision: String(repeating: "c", count: 40)))
        try check(editing.reloaded(from: approved, to: otherChange) == editing,
                  "A concurrent Git link must not clear an unrelated draft or change its recipients")
        let copy = editing.reloaded(from: approved, to: revised)
        try check(copy.id != editing.id && copy.text == editing.text && copy.address == editing.address &&
                  copy.recipients.isEmpty && copy.replacedBy == nil,
                  "An externally changed note leaves a new private draft without reviving the old decision")
        let memory = dir.appendingPathComponent("ProjectMemory")
        try SessionLinks.withLock(at: memory) {
            do { _ = try revised.saving(.save(copy), root: dir); throw CheckFailed("Expected a busy store") }
            catch ProjectNotebook.Failure.busy {}
        }
        try check(revised.visible(to: all).map(\.id) == [revision.id] && revised.notes.last?.replacedBy == revision.id,
                  "Superseded notes must stay out of current decisions")
        do { _ = try approved.saving(.remove(note.id), root: dir); throw CheckFailed("Lost update") }
        catch ProjectNotebook.Failure.conflict {}
        let removed = try revised.saving(.remove(revision.id), root: dir)
        let reopened = try ProjectNotebook.load(project: path, root: dir)
        let other = try ProjectNotebook.load(project: "/tmp/Other/Alpha", root: dir)
        try check(removed == reopened && reopened.visible(to: all).isEmpty && other.notes.isEmpty, "Persist scoped history without resurrection")
        let folder = dir.appendingPathComponent("ProjectMemory")
        guard let file = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first else {
            throw CheckFailed("Notebook missing")
        }
        let contents = try String(contentsOf: file, encoding: .utf8)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        try check(mode?.intValue == 0o600 && !contents.contains("TUN"), "Private saved note and locator only")
        try Data("broken".utf8).write(to: file)
        let failed = try? removed.saving(.remove(note.id), root: dir)
        let previous = try Data(contentsOf: file)
        try check(failed == nil && previous == Data("broken".utf8), "Do not overwrite unreadable memory")
    }

    static func passiveProjectIndex() throws {
        let base = "/Users/concertino-fixture"
        let folder = base + "/Desktop/Research project"
        let after = IndexedPath.root("file:///Users/concertino-fixture/Desktop/Research%20project/")
        try check(after == folder && IndexedPath.root(folder + "//./") == folder,
                  "Local file URIs and workspace names agree without opening desktop directories")
        try check(IndexedPath.root("file://untrusted.invalid/Users/test/Downloads/remote") == nil &&
                  IndexedPath.root("file:///Users/test/Desktop/%00/file") == nil &&
                  IndexedPath.root("file:///Users/test/Desktop/%2F/file") == nil &&
                  IndexedPath.root(folder + "/symlink/../a") == nil &&
                  IndexedPath.root("relative/folder") == nil, "Do not infer identities from ambiguous paths")
        for subpath in ["Desktop", "documents", "Downloads", "Library/Mobile Documents", "Library/CloudStorage",
                        "Library/Containers", ".Trash"] {
            try check(IndexedPath.metadataOnly("\(base)/\(subpath)/Project"), "Do not inspect \(subpath) while indexing")
        }
        try check(IndexedPath.metadataOnly("/Volumes/External/Project") &&
                  IndexedPath.metadataOnly("/System/Volumes/Data" + folder) &&
                  !IndexedPath.metadataOnly(base + "/Desktop-archive/A") &&
                  !IndexedPath.metadataOnly(base + "/Code/Project"), "Privacy path boundaries")
        let ghost = "/private/tmp/absent-\(UUID().uuidString)"
        let item = Session(agent: .codex, uuid: UUID().uuidString, title: "A", roots: [folder, ghost], updated: Date(),
                           archived: false, isChild: false, isSideChat: false, projectID: nil,
                           sourceFile: URL(fileURLWithPath: "/dev/null", isDirectory: false))
        let grouped = groupProjects([item], registered: [folder: [.codex], ghost: [.codex]])
        try check(grouped.count == 1 && grouped.first?.name == "Research project" && grouped.first?.sessions == [item],
                  "An inaccessible indexed folder is displayable from metadata, unrelated missing folders stay excluded")
    }

    static func connectionDetails() throws {
        let node = "  日本 | AnyTLS · 01 "
        let helper = "/Applications/Browser.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper"
        let sockets = VPSSocketSnapshot(
            table: ",state,bytes_in,bytes_out,\nBrowser.112,,5,2,\ntcp4 127.0.0.1:50102<->127.0.0.1:7897,Established,12,34,\n",
            addresses: [])
        let direct: [String: Any] = [
            "id": "d", "chains": ["DIRECT", "Group"], "upload": 2, "download": 4,
            "rule": "IPCIDR", "rulePayload": "192.0.2.0/24", "start": "2026-10-12T00:00:00Z",
            "metadata": ["network": "tcp", "sourceIP": "127.0.0.1", "sourcePort": 50102,
                         "inboundIP": "127.0.0.1", "inboundPort": "7897", "destinationIP": "::ffff:192.0.2.3",
                         "destinationPort": 443, "host": "", "sniffHost": "cdn.example.com"] as [String: Any]
        ]
        let proxy: [String: Any] = [
            "id": "p", "chains": [node, "Manual"], "upload": 5, "download": 9, "rule": "DomainSuffix",
            "rulePayload": "example.org", "start": "2026-10-12T08:00:00.123456789+08:00",
            "metadata": ["network": "udp", "destinationIP": "2001:db8::1", "destinationPort": "8443",
                         "host": "video.example.org", "sniffHost": "unused.example.org", "processPath": helper]
        ]
        let system: [String: Any] = [
            "id": "s", "chains": [node], "upload": 0, "download": 0, "start": "invalid",
            "metadata": ["network": "tcp", "processPath": "/usr/libexec/exampled", "destinationIP": "2001:db8::10",
                         "destinationPort": -1, "host": "https://user:pass@example.org/private?token=123"] as [String: Any],
            "rule": "ProcessPath", "rulePayload": "/Users/test/private/Worker"
        ]
        let unknown: [String: Any] = [
            "id": "x", "chains": [], "upload": 0, "download": 0, "rulePayload": "https://example.org/private",
            "rule": ["vendor extension"], "metadata": ["host": 42, "process": true, "destinationPort": 0] as [String: Any]
        ]
        var duplicate = proxy
        duplicate["chains"] = ["DIRECT"]
        var ignored = unknown
        ignored["id"] = ""
        let data = try JSONSerialization.data(withJSONObject: ["connections": [direct, unknown, system, proxy, duplicate, ignored]])
        let kinds: [String: MihomoConnection.Kind] = [node: .proxy]
        guard let summary = VPSApplicationSnapshot(data: data, sockets: sockets, kinds: kinds),
              let full = VPSApplicationSnapshot(data: data, sockets: sockets, includeDetails: true, kinds: kinds,
                                                resolve: { $0 == 112 ? helper : nil }),
              let rows = full.details, rows.count == 4 else { throw CheckFailed("decode per-connection details") }
        try check(summary.details == nil && summary.count == 4 && full.count == summary.count,
                  "ordinary app traffic polling must keep no connection details")
        try check(rows.map(\.id) == ["p", "d", "s", "x"], "unique streams sort by newest start then stable identifier")
        try check(rows[0].application == "Browser" && rows[0].destination == "video.example.org" &&
                  rows[0].route == node && rows[0].kind == .proxy && rows[0].transport == "UDP 8443" &&
                  rows[0].rule == "DomainSuffix" && rows[0].ruleValue == "example.org" &&
                  rows[0].download == 9 && rows[0].upload == 5, "show the concrete outbound verbatim and the matching rule")
        try check(rows[1].kind == .direct && rows[1].application == "Browser" && rows[1].transport == "TCP 443" &&
                  rows[1].address == "192.0.2.3" && rows[1].destination == "cdn.example.com" &&
                  rows[1].ruleValue == "192.0.2.0/24", "resolve direct clients, sniffed domains and mapped IPs")
        try check(rows[2].application == "exampled" && rows[2].destination == "2001:db8::10" &&
                  rows[2].startedAt == nil && rows[2].ruleValue == "Worker" && rows[2].port == nil,
                  "do not expose URLs or home directories when only an IP or process name is usable")
        try check(rows[3].kind == .other && rows[3].destination == nil && rows[3].application == nil &&
                  rows[3].rule == nil && rows[3].ruleValue == nil && rows[3].transport == nil,
                  "unknown routes and optional malformed metadata must not drop other streams or falsely imply direct")
        try check(["", "VIDEO", "2001:db8::1", "browser", "日本 |", "udp", "8443", "SUFFIX", "example.org"]
            .allSatisfy(rows[0].matches) && !rows[0].matches("Manual") && !rows[2].matches("private"),
                  "search display fields, including the IP, but not local paths or internal selection groups")
        for special in ["PASS", "REJECT", "REJECT-DROP"] {
            try check(MihomoConnection.kind(of: special) == .other, "a rejected route is neither direct nor a proxy")
        }
        try check(full.applicationsByRoute == [node: ["/Applications/Browser.app"]] &&
                  full.applicationsByRoute == summary.applicationsByRoute,
                  "Route membership should not need a previous speed reading or detailed connection data")
        try check(full.rates(since: nil).keys.sorted() == [node] &&
                  full.rates(since: nil)[node]?.keys.sorted() == ["/Applications/Browser.app"],
                  "displaying direct and unidentified streams must not change the proxy app summary")
        for body in [#"{"connections":null}"#, #"{"connections":[]}"#] {
            let empty = VPSApplicationSnapshot(data: Data(body.utf8), sockets: nil, includeDetails: true)
            try check(empty?.details?.isEmpty == true && empty?.count == 0, "an empty list is different from an unavailable controller")
        }
    }

    static func shortApplicationConnections() throws {
        let proxy = "node", app = "/Applications/ChatGPT.app"
        func entry(_ id: String, _ start: Any?, _ up: Int, _ down: Int, route: String = "node") -> [String: Any] {
            var row: [String: Any] = ["id": id, "chains": [route], "upload": up, "download": down,
                                      "metadata": ["processPath": app + "/Contents/MacOS/ChatGPT"]]
            row["start"] = start
            return row
        }
        func sample(_ second: Double, _ entries: [[String: Any]]) throws -> VPSApplicationSnapshot {
            let data = try JSONSerialization.data(withJSONObject: ["connections": entries])
            guard let snapshot = VPSApplicationSnapshot(data: data, sockets: nil, time: second,
                requestStartedAt: Date(timeIntervalSince1970: second - 0.1), sampledAt: Date(timeIntervalSince1970: second),
                kinds: [proxy: .proxy])
            else { throw CheckFailed("decode short connection sample") }
            return snapshot
        }
        let baseline = try sample(10, [entry("rerouted", "1970-01-01T00:00:09.99Z", 900, 900, route: "DIRECT")])
        let stamp = "1970-01-01T08:00:10.500123456+08:00"
        let first = try sample(12, [entry("once", stamp, 400, 600), entry("near", "1970-01-01T00:00:09.99Z", 6, 0),
                                    entry("old", "1970-01-01T00:00:09Z", 900, 900),
                                    entry("future", "1970-01-01T00:00:13Z", 900, 900),
                                    entry("missing", nil, 900, 900), entry("invalid", 123, 900, 900),
                                    entry("direct", stamp, 900, 900, route: "DIRECT"),
                                    entry("rerouted", "1970-01-01T00:00:09.99Z", 900, 900)])
        let rates = first.rates(since: baseline)
        try check(rates.count == 1 && rates[proxy]?[app]?.upload == 203 && rates[proxy]?[app]?.download == 300,
                  "count first bytes only for verified new VPS connections, including during the previous fetch")
        try check(first.rates(since: nil)[proxy]?[app]?.activity.isEmpty == true, "the first poll only establishes a baseline")
        let closed = try sample(14, [])
        try check(closed.rates(since: first).isEmpty, "a connection seen only once leaves no activity after closing")
        let continued = try sample(14, [entry("once", stamp, 400, 620), entry("old", nil, 1, 1),
                                        entry("whole", "1970-01-01T00:00:13Z", 0, 10)])
        let next = continued.rates(since: first)[proxy]?[app]
        try check(next?.upload == 0 && next?.download == 15, "continuing connections contribute only deltas and counter resets add no traffic")
    }

    static func applicationTraffic() throws {
        try shortApplicationConnections()
        try passiveProjectIndex()
        try connectionDetails()
        try MihomoRuleChecks.run()
        let table = ",state,bytes_in,bytes_out,\nGoogle Chrome H.112,,5,2,\n" +
            "tcp4 127.0.0.1:50102<->127.0.0.1:7897,Established,12,34,\n"
        let chrome = "/Applications/Google Chrome.app"
        let helper = chrome + "/Contents/Frameworks/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"
        let chat = "/Applications/ChatGPT.app"
        func snapshot(_ bytes: Int, download: Int = 100, directBytes: Int = 0, time: Double,
                      socketTable: String? = nil) throws -> VPSApplicationSnapshot {
            func row(_ id: String, _ path: String, _ routes: [String], _ port: Any = "7897",
                     direct: Bool = false) -> [String: Any] {
                ["id": id, "chains": routes, "upload": direct ? directBytes : bytes, "download": direct ? directBytes : download,
                 "metadata": ["type": "HTTPS", "network": "tcp", "processPath": path, "sourceIP": "127.0.0.1",
                              "sourcePort": "50102", "inboundIP": "127.0.0.1", "inboundPort": port]]
            }
            let rows = [row("a", "", ["node1", "group"], 7897), row("b", helper, ["node2", "group"]),
                        row("c", chat + "/Contents/MacOS/ChatGPT", ["node1"]),
                        row("d", "/usr/libexec/apsd", ["node1"]),
                        row("e", "/Applications/Clash Verge.app/Contents/MacOS/verge-mihomo", ["node1"]),
                        row("f", helper, ["DIRECT", "node1"], direct: true), row("g", "", ["node1"], "7898"),
                        row("h", "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", ["node1"]),
                        row("i", "/Applications/Safari.app/Contents/MacOS/Safari", ["DIRECT"], direct: true),
                        row("j", "", ["node1"], 7897 + 65536)]
            let data = try JSONSerialization.data(withJSONObject: ["connections": rows])
            let sockets = VPSSocketSnapshot(table: socketTable ?? table, addresses: [])
            guard let snapshot = VPSApplicationSnapshot(data: data, sockets: sockets, time: time,
                kinds: ["node1": .proxy, "node2": .proxy], resolve: { $0 == 112 ? helper : nil })
            else { throw CheckFailed("read current app connections") }
            return snapshot
        }
        let first = try snapshot(40, time: 10)
        let next = try snapshot(100, time: 12)
        let rates = next.rates(since: first)
        let mappedTable = table.replacingOccurrences(of: "tcp4 ", with: "tcp6 ")
            .replacingOccurrences(of: "127.0.0.1", with: "[::ffff:127.0.0.1]")
        let mapped = try snapshot(100, time: 12, socketTable: mappedTable)
        try check(mapped.rates(since: first)["node1"]?[chrome]?.upload == 30,
                  "IPv4-mapped client sockets match the proxy's IPv4 endpoints")
        let ipv6Table = mappedTable.replacingOccurrences(of: "::ffff:127.0.0.1", with: "::1")
        let ipv6 = try snapshot(100, time: 12, socketTable: ipv6Table)
        try check(ipv6.rates(since: first)["node1"]?[chrome] == nil,
                  "native IPv6 loopback stays distinct from IPv4 loopback")
        let apps = VPSApplicationRate.matching(["node1", "node2"], in: rates)
        try check(Set(apps.map(\.id)) == [chrome, chat] && apps.first(where: { $0.id == chrome })?.rate.upload == 60 &&
                  apps.first(where: { $0.id == chat })?.rate.upload == 30, "attribute app helpers, exclude system, direct and unmatched local sockets")
        try check(VPSApplicationRate.matching(["group"], in: rates).isEmpty &&
                  VPSApplicationRate.matching(["node2"], in: rates).map(\.id) == [chrome], "attribute only the actual VPS route")
        try check(apps.allSatisfy { $0.rate.activity == .sending } &&
                  first.rates(since: nil)["node1"]?[chrome]?.activity == .connected &&
                  next.rates(since: next)["node1"]?[chrome]?.activity == .connected, "idle and first samples do not animate")
        let directOnlyTraffic = try snapshot(100, directBytes: 8192, time: 14).rates(since: next)
        let idleApps = VPSApplicationRate.matching(["node1", "node2"], in: directOnlyTraffic)
        try check(directOnlyTraffic["DIRECT"] == nil && Set(idleApps.map(\.id)) == [chrome, chat] &&
                  idleApps.allSatisfy { $0.rate.activity.isEmpty },
                  "direct-only apps stay hidden and direct bytes never animate an app's idle VPS branch")
        let inbound = try snapshot(100, download: 140, time: 14)
        try check(inbound.rates(since: next)["node1"]?[chrome]?.activity == .receiving &&
                  inbound.rates(since: first)["node1"]?[chrome]?.activity == [.sending, .receiving], "app notes follow the actual byte direction")
        let empty = VPSApplicationSnapshot(data: Data(#"{"connections":[]}"#.utf8), sockets: nil)
        try check(empty?.rates(since: first).isEmpty == true, "closing the last connection removes its app")
        let nullList = VPSApplicationSnapshot(data: Data(#"{"connections":null}"#.utf8), sockets: nil)
        try check(nullList?.rates(since: first).isEmpty == true, "a null connection list also means no active connections")
        for invalid in [#"{"message":"unavailable"}"#, "{}", #"{"connections":{}}"#] {
            try check(VPSApplicationSnapshot(data: Data(invalid.utf8), sockets: nil) == nil,
                      "an invalid connection response must report unavailable application activity")
        }
        let locale = Locale(identifier: "en_US")
        for (rate, expected) in [(0.0, "0 B/s"), (-5.0, "0 B/s"), (Double.nan, "0 B/s"),
                                 (0.01, "<1 B/s"), (13, "13 B/s"), (27, "27 B/s"),
                                 (999, "999 B/s"), (999.96, "1 KB/s"), (1000, "1 KB/s"), (1250, "1.2 KB/s"),
                                 (999_950, "1 MB/s"), (3_140_000, "3.1 MB/s"), (1_000_000_000, "1 GB/s")] {
            try check(VPSByteRate.formatted(rate, locale: locale) == expected, "show the application rate as " + expected)
        }
    }

    static func networkRecovery() async throws {
        try applicationTraffic()
        let host = "192.0.2.12"
        let anytls = VPSPeer(address: host, port: 9443)
        let vless = VPSPeer(address: host, port: 443)
        let header = ",state,bytes_in,bytes_out,\n"
        let socket = "tcp4 192.0.2.1:50000<->\(host):9443,Established,"
        let unrelated = "tcp4 192.0.2.1:50001<->192.0.2.21:9443,Established,70,80,\n"
        let ended = "tcp4 192.0.2.1:50002<->\(host):443,TimeWait,100,120,\n"
        guard let idle = VPSSocketSnapshot(table: header + socket + "10,20,\n" + unrelated + ended, addresses: [host], sampledAt: 10),
              let active = VPSSocketSnapshot(table: header + socket + "10,30,\n" +
                "tcp4 192.0.2.1:50003<->\(host):443,Established,22,33,\n", addresses: [host], sampledAt: 12),
              let inbound = VPSSocketSnapshot(table: header + socket + "15,30,\n", addresses: [host], sampledAt: 14),
              let simultaneous = VPSSocketSnapshot(table: header + socket + "15,30,\n" +
                "tcp4 192.0.2.1:50004<->\(host):9443,Established,0,7,\n", addresses: [host], sampledAt: 14),
              let closed = VPSSocketSnapshot(table: header, addresses: [host], sampledAt: 15) else {
            throw CheckFailed("parse macOS TCP counters")
        }
        try check(idle.activity(since: nil) == [anytls: .connected] && idle.activity(since: idle) == [anytls: .connected],
                  "established, idle, unrelated and closed sockets stay distinct")
        try check(active.activity(since: idle) == [anytls: .sending, vless: [.receiving, .sending]] &&
                  inbound.activity(since: active) == [anytls: .receiving] &&
                  simultaneous.activity(since: active) == [anytls: [.sending, .receiving]] &&
                  closed.activity(since: active).isEmpty && VPSSocketSnapshot(table: "permission denied", addresses: [host]) == nil,
                  "track both directions across sockets and clear disconnected routes")
        let busy = active.rates(since: idle)
        try check(busy[anytls]?.upload == 5 && busy[vless]?.download == 11,
                  "use bytes per elapsed second for each peer")
        let combined = simultaneous.rates(since: active)
        try check(combined[anytls]?.upload == 3.5 && combined[anytls]?.download == 2.5 &&
                  closed.rates(since: active).isEmpty && idle.rates(since: idle)[anytls]?.upload == 0,
                  "combine sockets for the active route in each direction")
        _ = RecoveringDropFixture.takeCount()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RecoveringDropFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let service = IPQualityService()
        for expected: Bool? in [nil, nil, true] {
            let result = await service.lookup(ip: "192.0.2.255", using: session)
            try check(result.risk.dropped == expected, "retry DROP after HTTP and parsing failures")
        }
        let another = await service.lookup(ip: "192.0.2.254", using: session)
        try check(another.risk.dropped == true && RecoveringDropFixture.takeCount() == 3,
                  "reuse the recovered feed for a different address")

        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let sshConfig = sandbox.appendingPathComponent("ssh_config")
        try """
            Host ProdBox
                HostName 192.0.2.17
                Port 2222
                User fixture
            Host prodbox
                HostName 192.0.2.18
                Port 2200
            """.write(to: sshConfig, atomically: true, encoding: .utf8)
        for (alias, host, port) in [("ProdBox", "192.0.2.17", 2222), ("prodbox", "192.0.2.18", 2200)] {
            let entry = try VPSEndpoint(host: alias)
            let saved = try JSONDecoder().decode(VPSEndpoint.self, from: JSONEncoder().encode(entry))
            guard let (status, output) = await VPSDiagnostics.run("/usr/bin/ssh", ["-G", "-F", sshConfig.path] + saved.sshDestination, timeout: 4),
                  status == 0 else { throw CheckFailed("could not read the fixture SSH configuration") }
            let resolved = VPSDiagnostics.destination(output, for: saved)
            try check(resolved.host == host && resolved.port == UInt16(port), "SSH must match the case of the persisted alias")
        }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let profile = sandbox.appendingPathComponent("profile.yaml")
        let probe = VPSRouteProbe(script: root.appendingPathComponent("Sources/Concertino/Probe/vps_routes.rb"),
                                  engine: sandbox.appendingPathComponent("no-engine"), profile: profile)
        let target = try VPSEndpoint(host: "127.0.0.1", port: 1)
        guard case .ssh = await VPSDiagnostics.routes(target, probe: probe) else { throw CheckFailed("absent profile permits SSH") }
        try "proxies: []".write(to: profile, atomically: true, encoding: .utf8)
        guard case .ssh = await VPSDiagnostics.routes(target, probe: probe) else { throw CheckFailed("empty profile permits SSH") }
        try "proxies: [{name: Test, server: 127.0.0.1, port: 9443, type: anytls}]".write(to: profile, atomically: true, encoding: .utf8)
        guard case .proxy(let nodes, false) = await VPSDiagnostics.routes(target, probe: probe), nodes.first?.port == 9443 else {
            throw CheckFailed("matching profile selects the proxy")
        }
        for invalid in ["proxies: [", "proxies: broken"] {
            try invalid.write(to: profile, atomically: true, encoding: .utf8)
            guard case .unavailable = await VPSDiagnostics.routes(target, probe: probe) else { throw CheckFailed("invalid profile selects no route") }
        }
        let result = await VPSDiagnostics.test(target, sshConfiguration: URL(fileURLWithPath: "/dev/null"), probe: probe)
        let saved = try JSONDecoder().decode(VPSSample.self, from: JSONEncoder().encode(result))
        guard case .unavailable = saved.routePlan, saved.downloadMbps == nil, saved.uploadMbps == nil else {
            throw CheckFailed("refresh and reopening preserve an unreadable profile without testing SSH")
        }
    }

    static func network() async throws {
        let api = URLSessionConfiguration.ephemeral
        api.protocolClasses = [NetworkFixture.self]
        let session = URLSession(configuration: api)
        defer { session.invalidateAndCancel() }
        let address4 = await NetworkDiagnostics.address(.v4, using: session)
        let address6 = await NetworkDiagnostics.address(.v6, using: session)
        try check(address4?.0.asn == 64496 && address4?.1 == "IP.SB" && address6?.1 == "ipify" &&
                  address6?.0.ip == "2001:db8::1", "address families, metadata and fallback")
        let geo = Ping0Exit(data: Data("2001:db8::1\r\nExample region\r\nAS64496\r\nExample ISP\r\n".utf8), family: .v6)
        try check(geo?.matches("2001:db8:0:0:0:0:0:1", family: .v6) == true && geo?.organization == "Example ISP" &&
                  geo?.matches("2001:db8::2", family: .v6) == false, "attribute Ping0 results to the reported exit")
        try check(Ping0Exit(data: Data("192.0.2.1\nExample\nAS64496\nExample".utf8), family: .v6) == nil &&
                  Ping0Exit(data: Data("<html>Unavailable</html>".utf8), family: .v4) == nil, "validate Ping0 families and payloads")
        let response = await NetworkDiagnostics.responseTime(NetworkDiagnostics.sites[0].url, using: session)
        try check(response?.status == 403 && response?.successfulMilliseconds == nil, "no successful timing for a rejected request")
        try check(HTTPReading(milliseconds: 1200, status: 204).successfulMilliseconds == 1200 &&
                  HTTPReading(milliseconds: 71, status: 302).successfulMilliseconds == 71 &&
                  HTTPReading(milliseconds: 200, status: 503).successfulMilliseconds == nil, "show timings only for successful or redirect responses")
        func fixtureURL(_ name: String) -> URL {
            URL(string: "https://warmup.test/" + name + "/" + UUID().uuidString)!
        }
        let medianURL = fixtureURL("median")
        let median = await NetworkDiagnostics.responseTime(medianURL, using: session)
        try check(NetworkFixture.takeCount(medianURL) == 4 && median?.status == 201,
                  "discard warm-up and select the median of exactly three timed HEAD requests")
        let refusedURL = fixtureURL("refused")
        let refused = await NetworkDiagnostics.responseTime(refusedURL, using: session)
        try check(NetworkFixture.takeCount(refusedURL) == 4 && refused?.status == 429 && refused?.successfulMilliseconds == nil,
                  "a rejected sample cannot be masked by earlier successful samples")
        let timeoutURL = fixtureURL("timeout")
        let timeout = await NetworkDiagnostics.responseTime(timeoutURL, using: session)
        try check(NetworkFixture.takeCount(timeoutURL) == 3 && timeout == nil, "a timed-out sample yields no median")
        try check(response?.signal == .httpError && HTTPReading(milliseconds: 299, status: 200).signal == .fast &&
                  HTTPReading(milliseconds: 300, status: 200).signal == .moderate &&
                  HTTPReading(milliseconds: 999, status: 200).signal == .moderate &&
                  HTTPReading(milliseconds: 1000, status: 200).signal == .slow, "latency thresholds and HTTP error priority")
        try check(NetworkDiagnostics.sites.map(\.id) == [
            "google", "youtube", "bilibili", "github", "cloudflare", "chatgpt", "muse", "gemini",
            "claude", "x", "facebook", "threads", "microsoft", "apple"
        ], "only the selected sites are probed")
        let sites = NetworkDiagnostics.sites
        try check(sites.first { $0.id == "claude" }?.url.host == "claude.ai" &&
                  sites.first { $0.id == "microsoft" }?.url.host == "www.microsoft.com" &&
                  sites.count.isMultiple(of: 2), "Keep both columns balanced with the official service hosts")
        try check(sites.last?.name == "Apple" && sites.last?.url.absoluteString == "https://apple.com/robots.txt",
                  "Apple completes the second column with a lightweight probe on apple.com")
        let gemini = sites.first { $0.id == "gemini" }
        try check(gemini?.url.absoluteString == "https://gemini.google.com/generate_204" &&
                  sites.filter { $0.id != "gemini" }.allSatisfy { $0.url.path == "/robots.txt" },
                  "every site except Gemini uses robots.txt")
        try check(Set(sites.map(\.id)).count == sites.count && sites.allSatisfy { $0.url.scheme == "https" },
                  "unique HTTPS site entries")
        let qualityAPI = URLSessionConfiguration.ephemeral
        qualityAPI.protocolClasses = [QualityFixture.self]
        let qualitySession = URLSession(configuration: qualityAPI)
        defer { qualitySession.invalidateAndCancel() }
        let service = IPQualityService()
        let observed = await service.lookup(ip: "192.0.2.6", using: qualitySession)
        try check(observed.networkType == .idc && observed.typeSource?.hasPrefix("RDAP") == true && observed.origin == .broadcast,
                  "type evidence and registration must be address specific")
        try check(observed.risk.finding == "On %@ lists" && observed.risk.listings == 2, "report corroborating feeds")
        try check(observed.allocationPrefix == "192.0.2.0/24" && observed.registeredRange == "192.0.2.0 – 192.0.2.255" &&
                  observed.route?.prefix == "192.0.2.0/24" && observed.route?.authorizations[64496] == .valid,
                  "retain address-specific registration and validate the observed route")
        let clear = await service.lookup(ip: "192.0.2.7", using: qualitySession)
        try check(clear.risk.finding == "No known flags" && clear.risk.sourcesChecked == 3 &&
                  clear.risk.ipsumPublished != nil && clear.risk.dropPublished != nil, "complete, dated negative finding")
        let partial = await service.lookup(ip: "192.0.2.8", using: qualitySession)
        try check(partial.risk.finding == "Partial coverage" && partial.risk.sourcesChecked == 2 &&
                  partial.route?.origins == [64496, 64497] && partial.route?.authorizations[64497] == .invalidASN,
                  "report incomplete coverage and distinguish multiple origins with different authorizations")
        let anycast = await service.lookup(ip: "192.0.2.9", using: qualitySession)
        try check(anycast.anycast && anycast.origin == .conflicting && anycast.ipinfoCountry == nil,
                  "anycast cannot certify a single native country")
        let unsigned = await service.lookup(ip: "192.0.2.10", using: qualitySession)
        let mismatch = await service.lookup(ip: "192.0.2.11", using: qualitySession)
        try check(unsigned.route?.authorizations[64498] == .noRecord && mismatch.route?.authorizations.isEmpty == true,
                  "distinguish missing authorization from a response for the wrong prefix")
        let high = await service.lookup(ip: "192.0.2.255", using: qualitySession)
        try check(high.risk.finding == "Blocklisted range", "a DROP match is independent evidence")
        let aws = await service.lookup(ip: "198.51.100.3", using: qualitySession)
        let gcp = await service.lookup(ip: "203.0.113.4", using: qualitySession)
        try check(aws.networkType == .idc && aws.typeSource == "Amazon EC2" && gcp.networkType == .idc && gcp.typeSource == "Google Cloud" && aws.origin == nil,
                  "published infrastructure ranges and mismatched RDAP responses")
        try check(aws.route == nil, "ignore a route outside the queried address")
        var origin = observed
        origin.allocated = "JP"
        try check(origin.origin == .conflicting, "different allocation and assignment countries are ambiguous")
        origin.registered = "JP"
        try check(origin.origin == .native, "concordant registration and geolocation")
        origin.maxmindCountry = "US"
        try check(origin.origin == .conflicting, "geolocation disagreement is not a broadcast classification")
        origin.maxmindCountry = nil
        try check(origin.origin == nil, "one geolocation source is insufficient")
        origin.maxmindCountry = "JP"
        origin.registered = nil
        try check(origin.origin == nil, "a failed specific registration cannot certify native status")
        let local = try VPSEndpoint(host: "192.0.2.6")
        try check(IPQualityService.savedVPS(ip: "192.0.2.6", servers: [local]) == local &&
                  IPQualityService.savedVPS(ip: "192.0.2.7", servers: [local]) == nil, "only the saved VPS itself matches")
        try check(IPQualityService.registeredType("Broadband and hosting") == nil &&
                  IPQualityService.registeredType("No residential use") == nil &&
                  IPQualityService.registeredType("metadata center") == nil &&
                  IPQualityService.registeredType("Transit") == nil && IPQualityService.registeredType("Broadband LTE") == .isp, "ambiguous network descriptions stay unknown")
        let now = ISO8601DateFormatter().date(from: "2026-11-29T00:00:00Z")!
        func recent(_ date: String, number: String = "192.0.2.6") -> Bool? {
            let data = Data(#"{"ip":{"number":"\#(number)","count":2,"maxdate":"\#(date)"}}"#.utf8)
            return IPQualityService.parseISC(data, ip: "192.0.2.6", now: now)?.recent
        }
        try check(recent("2026-11-29") == true && recent("2026-10-31") == true && recent("2026-10-30") == false &&
                  recent("2026-11-30") == nil && recent("2026-11-29", number: "192.0.2.7") == nil &&
                  IPQualityService.parseISC(Data(#"{"ip":{"number":"192.0.2.6","count":true,"maxdate":"2026-11-29"}}"#.utf8), ip: "192.0.2.6", now: now) == nil &&
                  IPQualityService.parseISC(Data(#"{"ip":{"number":"192.0.2.6","count":false,"maxdate":null}}"#.utf8), ip: "192.0.2.6", now: now) == nil,
                  "ISC coverage, observation window and boolean count rejection")
        try check(ReputationIndex(data: Data("<html>unavailable</html>".utf8)) == nil &&
                  IPRisk(listings: nil, dropped: nil).finding == nil, "failed feeds do not clear reputation")
        let oldRun = try JSONDecoder().decode(VPSSample.self, from: Data(#"{"id":1,"pingLoss":8,"tcpMilliseconds":[2]}"#.utf8))
        try check(oldRun.routes == nil && oldRun.pingLoss == 8, "old VPS results remain readable for log migration")
        let metadata = try JSONDecoder().decode(VPSRouteReading.self, from: Data(#"{"name":"Test","kind":"AnyTLS","port":9443}"#.utf8))
        try check(metadata.downloads == nil && metadata.uploads == nil, "configured routes are available before measuring")
        let target = try VPSEndpoint(host: " Example.COM ")
        let alias = try VPSEndpoint(host: "qa_vps")
        let savedAlias = try JSONDecoder().decode(VPSEndpoint.self, from: JSONEncoder().encode(alias))
        try check(savedAlias.sshDestination == ["--", "qa_vps"],
                  "OpenSSH aliases with underscores are accepted only in the SSH host field")
        try check(target.name == "Example.COM" && target.sshDestination == ["--", "Example.COM"], "trim dotted SSH hosts without changing their case")
        let named = try VPSEndpoint(name: "VPS", host: "[::1]", port: 2222, user: "alice")
        let decoded = try JSONDecoder().decode(VPSEndpoint.self, from: JSONEncoder().encode(named))
        try check(named == decoded && named.id == "alice@[::1]:2222", "IPv6 endpoint round trip")
        let oldEndpoint = try JSONDecoder().decode(VPSEndpoint.self, from: Data(#"{"name":"VPS","host":"example.org"}"#.utf8))
        let oldCustom = try JSONDecoder().decode(VPSEndpoint.self, from: Data(#"{"name":"VPS","host":"example.org","testTarget":"speed.example.org:8443/check"}"#.utf8))
        let encoded = try JSONEncoder().encode(oldCustom)
        try check(oldCustom == oldEndpoint && !String(decoding: encoded, as: UTF8.self).contains("testTarget") &&
                  VPSTestTarget.downloadURL == "https://speed.cloudflare.com/__down?bytes=4194304" &&
                  VPSTestTarget.uploadURL == "https://speed.cloudflare.com/__up",
                  "legacy custom targets are ignored without dropping the saved server")
        for host in ["", "-o", "alice@host", "a/b", "a b", "x:y", "ssh://example.com", "a..b"] {
            try check((try? VPSEndpoint(host: host)) == nil, "invalid server entry")
        }
        let resolved = VPSDiagnostics.destination("hostname 192.0.2.1\nport 2222\n", for: target)
        try check(resolved.host == "192.0.2.1" && resolved.port == 2222, "honor SSH alias and port")
        let lossy = VPSPing(summary: "25 packets transmitted, 21 packets received, 16.0% packet loss")
        let short = VPSPing(summary: "4 transmitted, 0 received, 100.0% packet loss")
        try check(lossy?.received == 21 && lossy?.sent == 25 && lossy?.loss == 16 && short?.loss == 100 &&
                  VPSPing(summary: "0 packets transmitted, 0 received") == nil &&
                  VPSPing(summary: "unknown host") == nil, "show actual reply counts and distinguish unavailable ping")
        try check(VPSDiagnostics.transferRate(status: 0, report: "200 4194304 1") == 33.554432 &&
                  VPSDiagnostics.transferRate(status: 28, report: "200 4194304 15") == nil &&
                  VPSDiagnostics.transferRate(status: 0, report: "200 1024 0.1") == nil &&
                  VPSDiagnostics.transferRate(status: 0, report: "403 4194304 1") == nil, "count only completed transfers")
        try check(VPSSample.median([12, 7, 10, 3]) == 8.5 && VPSSample.median([]) == nil, "median of valid samples")
    }

    static func profileAccents() throws {
        let suite = "io.github.idealstarry.concertino.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        for agent in Agent.allCases {
            let fresh = ProfileAccent.load(for: agent, from: defaults)
            try check(fresh.preset == .blue && fresh.rgb == 0x2C67C5, "new profiles select the named Blue preset")
        }
        defaults.set(["codex": 0x00428A, "antigravity": 0x34A853], forKey: "profileColors")
        var codex = ProfileAccent.load(for: .codex, from: defaults)
        try check(codex.preset == .custom && ProfileAccent.hex(codex.rgb) == "#00428A", "preserve legacy custom RGB")
        try check(ProfileAccent.load(for: .antigravity, from: defaults).preset == .blue, "migrate legacy default green to Blue")

        let legacy = Data(#"{"preset":"Default","customRGB":34192}"#.utf8)
        defaults.set(legacy, forKey: "profileAccent.antigravity")
        var agy = ProfileAccent.load(for: .antigravity, from: defaults)
        try check(agy.preset == .blue, "migrate explicit Default to Blue")
        agy.select(.custom)
        try check(agy.preset == .custom && agy.rgb == 34192, "migration retains the previous custom choice")
        agy.save(for: .antigravity, in: defaults)

        codex.select(.purple)
        codex.save(for: .codex, in: defaults)
        codex = ProfileAccent.load(for: .codex, from: defaults)
        try check(codex.preset == .purple && codex.rgb == 0x8952EE, "reopening keeps the selected Purple preset")
        codex.select(.custom)
        try check(codex.preset == .custom && codex.rgb == 0x00428A, "switching back recalls the custom color")

        defaults.set(Data(#"{"preset":"Custom","customRGB":10640383}"#.utf8), forKey: "profileAccent.codex")
        try check(ProfileAccent.load(for: .codex, from: defaults).rgb == 0xA25BFF, "Preserve an existing Custom #A25BFF")
        for preset in ProfileAccent.Preset.allCases {
            guard let value = preset.rgb else { continue }
            codex.setCustom(value)
            codex.save(for: .codex, in: defaults)
            try check(codex.preset == preset && ProfileAccent.load(for: .codex, from: defaults).preset == preset,
                      "picker and hex input recognize each exact preset before and after reopening")
        }
        codex.setCustom(0xA25BFE)
        codex.save(for: .codex, in: defaults)
        codex = ProfileAccent.load(for: .codex, from: defaults)
        try check(codex.preset == .custom && codex.rgb == 0xA25BFE &&
                  ProfileAccent.load(for: .antigravity, from: defaults) == agy, "keep distinct custom colors per agent")
        try check(ProfileAccent.parseHex(" #a67df2\n") == 0xA67DF2 && ProfileAccent.parseHex("000001") == 1 &&
                  ["", "#abc", "##123456", "+12345", "FFFFFF00", "00xx00"].allSatisfy { ProfileAccent.parseHex($0) == nil },
                  "normalize six-digit RGB and reject incomplete, signed or alpha values")
    }

    static func history() async throws {
        try WorkSummaryChecks.run()
        #if CONCERTINO_PORTABLE_TEST
        try GroupRouterTests.run()
        try await CodexGroupHostChecks.run()
        try AntigravityGroupHostChecks.run()
        try CodexGroupActivityChecks.run()
        try AntigravityGroupActivityChecks.run()
        try GroupArrangementChecks.run()
        try GroupTurnOptionsChecks.run()
        try await GroupArchiveChecks.run()
        #endif
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: directory) }
        let file = directory.appendingPathComponent("test.jsonl")
        let now = Date(timeIntervalSince1970: 1_797_000_000)
        let stamp = ISO8601DateFormatter().string(from: now)
        let test = Session(agent: .codex, uuid: UUID().uuidString.lowercased(), title: "Example",
                           roots: [], created: now, updated: now, archived: false, isChild: false,
                           isSideChat: false, projectID: nil, sourceFile: file)
        let text = "Fixed the panel position."
        let json = #"""
        {"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"user_message","message":"Updated a private draft."}}
        {"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"task_started","turn_id":"a"}}
        {"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"agent_message","phase":"commentary","message":"Updated a draft."}}
        {"timestamp":"\#(stamp)","type":"response_item","payload":{"role":"assistant","type":"message","phase":"commentary","content":[{"type":"output_text","text":"Updated a draft."}]}}
        {"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"agent_message","phase":"final_answer","message":"\#(text)"}}
        {"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"task_complete","turn_id":"a"}}
        {"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"task_complete","last_agent_message":"I will check again."}}
        {"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"task_started","turn_id":"b"}}
        {"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"agent_message","phase":"final_answer","message":"Added a note."}}
        {"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"turn_aborted","turn_id":"b"}}
        {"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"task_complete","turn_id":"b","last_agent_message":"Added a note."}}
        {"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"task_complete","last_agent_message":"Updated password for test@example.com"}}
        {"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"task_started","turn_id":"c","collaboration_mode_kind":"plan"}}
        {"type":"turn_context","payload":{"turn_id":"c","model":"gpt-6.3-astra","effort":"persistent","service_tier":"priority"}}
        {"type":"response_item","payload":{"type":"function_call_output","output":{"type":"turn_context","model":"unrelated","effort":"low"}}}
        {"timestamp":"\#(stamp)","type":"response_item","payload":{"role":"assistant","type":"message","phase":"final_answer","content":[{"type":"output_text","text":"Fixed an icon."}]}}
        {"timestamp":"\#(stamp)","type":"response_item","payload":{"role":"user","type":"message","phase":"commentary","content":[{"type":"output_text","text":"Updated a prompt."}]}}
        {"timestamp":"\#(stamp)","type":"response_item","payload":{"role":"assistant","type":"reasoning","phase":"commentary","content":[{"type":"output_text","text":"Updated a plan."}]}}
        {"timestamp":"\#(stamp)","type":"response_item","payload":{"role":"assistant","type":"message","phase":"commentary","content":[{"type":"input_text","text":"Updated input."},{"type":"output_text","text":"Checking the layout."}]}}
        {"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"task_complete","turn_id":"c","last_agent_message":"Checking the layout."}}
        {"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"agent_message","phase":"commentary","message":"Verified an API key."}}
        """#
        try Data(json.utf8).write(to: file)
        let interval = now.addingTimeInterval(-60)...now
        let history = SessionHistory()
        let first = await history.read([test], agents: [.codex], during: interval)
        try check(first.map(\.preview) == [text, "I will check again."] && first.map(\.isOutcome) == [true, false],
                  "only closed assistant replies should appear and plans must not count as results")
        let timeline = await history.read([test], agents: [.codex], during: interval, includeProgress: true)
        try check(timeline.filter(\.isProgress).map(\.preview) == ["Updated a draft.", "Checking the layout."] &&
                  timeline.filter(\.isOutcome).map(\.preview) == [text],
                  "only visible, distinct assistant updates belong in the timeline, never in the review")
        let snapshot = try TranscriptSnapshot.load(test)
        let cached = try TranscriptSnapshot.load(test, cached: snapshot)
        let messages = cached.messages
        try check(cached.replySettings == RecordedReplySettings(model: "gpt-6.3-astra", effort: "persistent",
                                                                mode: "plan", speed: "priority"),
                  "use the current turn's metadata, ignoring tool output and retaining settings on cache hits")
        try check(messages.map(\.text) == snapshot.messages.map(\.text) && snapshot.byteCost > 0,
                  "a cached transcript must match its original read")
        try check(first[0].messageID(in: messages) == 2 && first[0].messageID(in: messages + messages) == nil,
                  "locate a matching assistant reply, never guess between identical replies")
        let priorDate = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
        let revised = json.replacingOccurrences(of: "panel", with: "table")
        try Data(revised.utf8).write(to: file, options: .atomic)
        try fm.setAttributes([.modificationDate: priorDate], ofItemAtPath: file.path)
        let replacement = try TranscriptSnapshot.load(test, cached: snapshot)
        try check(replacement.messages[2].text == "Fixed the table position.", "same-size replacements invalidate full transcripts")
        let latest = await history.read([test], agents: [.codex], during: interval)
        try check(latest.first?.preview == "Fixed the table position.", "a same-size replacement must bypass cached excerpts")
        let nextTurn = #"{"type":"turn_context","payload":{"turn_id":"d","model":"new-model"}}"#
        try Data((revised + "\n" + nextTurn).utf8).write(to: file)
        let next = try TranscriptSnapshot.load(test, cached: replacement)
        try check(next.replySettings == RecordedReplySettings(model: "new-model"),
                  "a different turn may not inherit old mode or effort evidence")
        let nested = #"{"type":"turn_context","payload":{"collaboration_mode":{"mode":"default","settings":{"model":"next","reasoning_effort":"low"}}}}"#
        try Data(nested.utf8).write(to: file)
        let nestedSettings = try TranscriptSnapshot.load(test).replySettings
        try check(nestedSettings == RecordedReplySettings(model: "next", effort: "low", mode: "default"),
                  "read collaboration settings from clients that store them together")
        let start = #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"d","collaboration_mode_kind":"plan"}}"#
        let split = Array(repeating: nested, count: 31) + [start, nextTurn]
        try Data(split.joined(separator: "\n").utf8).write(to: file)
        let splitSettings = try TranscriptSnapshot.load(test).replySettings
        try check(splitSettings == RecordedReplySettings(model: "new-model", mode: "plan"),
                  "join a turn and its mode even when the settings records straddle a read batch")
        try Data((split + [start]).joined(separator: "\n").utf8).write(to: file)
        let pending = try TranscriptSnapshot.load(test).replySettings
        try check(pending == RecordedReplySettings(mode: "plan"),
                  "a new task without context clears the preceding model and effort")
        try fm.removeItem(at: file)
        let missing = try? TranscriptSnapshot.load(test, cached: replacement)
        try check(missing == nil, "a removed source must not produce a successful cached read")
        try Data(revised.utf8).write(to: file)
        var archived = test
        archived.archived = true
        let disabled = await history.read([test, archived], agents: [], during: interval)
        let hidden = await history.read([archived], agents: [.codex], during: interval)
        try check(disabled.isEmpty && hidden.isEmpty, "never surface cached results after source or visibility changes")

        let db = directory.appendingPathComponent("test.db")
        let ag = Session(agent: .antigravity, uuid: UUID().uuidString.lowercased(), title: "AG",
                         roots: [], updated: now, archived: false, isChild: false,
                         isSideChat: false, projectID: nil, sourceFile: db)
        let time = blob(field(8, integer(1, Int(now.timeIntervalSince1970))))
        func answer(_ text: String) -> String { blob(field(20, string(8, text) + string(1, "Ignored fallback."))) }
        try database(db, """
            CREATE TABLE steps(idx INTEGER, step_type INTEGER, status INTEGER, step_payload BLOB, metadata BLOB);
            INSERT INTO steps VALUES
            (1,14,3,NULL,NULL),(2,15,3,\(answer("Added draft.")),\(time)),(3,132,3,NULL,NULL),
            (4,15,3,\(answer("Updated the release notes.")),\(time)),(5,17,3,NULL,NULL),
            (6,14,3,NULL,NULL),(7,15,3,\(answer("Fixed a file.")),\(time)),(8,15,6,NULL,NULL),
            (9,101,3,NULL,NULL),(10,15,3,\(answer("已修复导航的间距问题。")),\(time));
            """)
        let results = await history.read([ag], agents: [.antigravity], during: interval)
        try check(results.map(\.preview) == ["Updated the release notes.", "已修复导航的间距问题。"] && results.allSatisfy(\.isOutcome),
                  "do not report intermediate or cancelled Antigravity steps")
        let transcript = try LocalIndex.messages(for: ag)
        try check(results.last?.messageID(in: transcript) == 10, "find the original Antigravity step")
        var writer: OpaquePointer?
        try check(sqlite3_open(db.path, &writer) == SQLITE_OK, "open WAL test writer")
        defer { sqlite3_close(writer) }
        try check(sqlite3_exec(writer, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;", nil, nil, nil) == SQLITE_OK,
                  "set up WAL test")
        let original = try TranscriptSnapshot.load(ag)
        let freshBody = "Verified the new data."
        let sql = "UPDATE steps SET step_payload=\(answer(freshBody)) WHERE idx=10"
        try check(sqlite3_exec(writer, sql, nil, nil, nil) == SQLITE_OK, "change a step in the WAL")
        let refreshed = try TranscriptSnapshot.load(ag, cached: original)
        let restored = await history.read([ag], agents: [.antigravity], during: interval)
        try check(original.messages.last?.text != freshBody && refreshed.messages.last?.text == freshBody &&
                  restored.last?.preview == freshBody, "a WAL commit must invalidate both views")

        func afterCommit(_ changes: String) async throws -> [SessionReply] {
            try check(sqlite3_exec(writer, changes, nil, nil, nil) == SQLITE_OK, "edit a live transcript")
            let rows = await history.read([ag], agents: [.antigravity], during: interval)
            let fresh = try AntigravitySource.history(in: ag, since: interval.lowerBound)
            try check(rows.map(\.id) == fresh.map(\.id) && rows.map(\.preview) == fresh.map(\.preview),
                      "reusing earlier replies must match a fresh scan after edits")
            return rows
        }
        let editedText = "Updated the release cards."
        let edited = try await afterCommit("UPDATE steps SET step_payload=\(answer(editedText)) WHERE idx=4")
        try check(edited.first?.preview == editedText && edited.last?.id == restored.last?.id,
                  "a same-length edit at the same step and timestamp must replace the old excerpt")
        let peer = Session(agent: .antigravity, uuid: UUID().uuidString, title: "Peer", roots: [],
                           updated: now, archived: false, isChild: false, isSideChat: false, projectID: nil, sourceFile: db)
        let separate = try AntigravitySource.history(in: peer, since: interval.lowerBound, reusing: edited)
        try check(separate.count == edited.count && separate.allSatisfy { $0.sessionID == peer.id },
                  "identical steps in another conversation retain their own identity")
        let earlier = blob(field(8, integer(1, Int(now.timeIntervalSince1970) - 2)))
        let retimed = try await afterCommit("UPDATE steps SET metadata=\(earlier) WHERE idx=4")
        try check(retimed.first?.date == now.addingTimeInterval(-2), "timestamps survive a metadata-only change")
        let recentHistory = SessionHistory()
        let recent = await recentHistory.read([ag], agents: [.antigravity], during: now.addingTimeInterval(-1)...now)
        let expanded = await recentHistory.read([ag], agents: [.antigravity], during: interval)
        try check(recent.map(\.preview) == [freshBody] && expanded.map(\.id) == retimed.map(\.id),
                  "expanding a cached history window restores earlier turns without duplicating the recent reply")
        let moved = try await afterCommit("UPDATE steps SET idx=idx+20 WHERE idx<=5")
        try check(moved.map(\.preview) == [freshBody, editedText], "reordered inputs must reorder their final answers")
        let removed = try await afterCommit("DELETE FROM steps WHERE idx=10")
        try check(removed.map(\.preview) == [editedText], "a removed turn must disappear from the timeline")
        let interrupted = try await afterCommit("UPDATE steps SET status=6 WHERE idx=24")
        try check(interrupted.isEmpty, "a cancelled generation must invalidate the previous final answer")
    }

    static func retainedUsage() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        let root = home.appendingPathComponent(".codex")
        let sessions = root.appendingPathComponent("sessions")
        let legacy = home.appendingPathComponent("cache")
        let history = home.appendingPathComponent("counts")
        try fm.createDirectory(at: sessions, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let id = UUID().uuidString.lowercased()
        let iso = ISO8601DateFormatter()
        let timestamp = iso.string(from: now)
        let path = sessions.appendingPathComponent("rollout-\(id).jsonl")
        let log = [
            #"{"type":"session_meta","timestamp":"\#(timestamp)","payload":{"id":"\#(id)"}}"#,
            #"{"type":"turn_context","payload":{"model":"gpt-6.3-astra"}}"#,
            #"{"type":"event_msg","timestamp":"\#(timestamp)","payload":{"type":"user_message","message":"private body"}}"#,
            #"{"type":"event_msg","timestamp":"\#(timestamp)","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":100},"last_token_usage":{"total_tokens":100,"input_tokens":90,"cached_input_tokens":10,"output_tokens":10}}}}"#
        ].joined(separator: "\n")
        try log.write(to: path, atomically: true, encoding: .utf8)
        let old = await LocalIndex(home: home, activityCacheDirectory: legacy).scan(now: now, agents: [.codex])
        guard let original = old.profiles[.codex]?.apiEstimate.dollars else { throw CheckFailed("missing original estimate") }
        // A pre-upgrade conversation is gone. Its only surviving record is a
        // counter cache, not a live or archived session.
        try fm.removeItem(at: path)
        let hidden = LocalIndex(home: home, activityCacheDirectory: legacy, usageHistoryDirectory: history)
        _ = await hidden.catalog(now: now)
        _ = await hidden.scan(now: now, agents: [])
        try check(!fm.fileExists(atPath: history.path), "metadata-only reads and disabled sources never open usage history")
        let isolated = LocalIndex(home: home, codexHome: home.appendingPathComponent("elsewhere"),
                                  activityCacheDirectory: legacy, usageHistoryDirectory: history)
        let other = await isolated.scan(now: now, agents: [.codex])
        try check(other.profiles[.codex]?.apiEstimate.pricedRequests == 0, "never import counts across client homes")
        func reader() -> LocalIndex {
            LocalIndex(home: home, activityCacheDirectory: legacy, usageHistoryDirectory: history)
        }
        for index in [hidden, reader()] {
            let saved = await index.scan(now: now, agents: [.codex])
            let chart = await index.tokenActivity(for: .codex, in: saved)
            guard let profile = saved.profiles[.codex] else { throw CheckFailed("missing usage profile") }
            try check(profile.apiEstimate.retained?.dollars == original && profile.apiEstimate.dollars == original &&
                      profile.apiEstimate.retained?.tokens == 100 && profile.recordedWeekTokens == 100 &&
                      profile.todayHourlyTokens.reduce(0,+) == 100 && profile.breakdown.total == 100 &&
                      chart.tokens.values.reduce(0,+) == 100, "detached counts survive restarts and match both charts")
            try check(saved.sessions.isEmpty && saved.projects.isEmpty && profile.readings.isEmpty &&
                      profile.topSessions.isEmpty && profile.quotas.isEmpty, "counts never recreate a thread or a quota report")
            if fm.fileExists(atPath: legacy.path) { try fm.removeItem(at: legacy) }
        }
        let afterRestart = reader()
        let clean = await isolated.scan(now: now, agents: [.codex])
        try check(clean.profiles[.codex]?.apiEstimate.retained == nil, "persisted history is scoped to the exact client home")
        let clone = UUID().uuidString.lowercased()
        try log.replacingOccurrences(of: id, with: clone).write(to: path, atomically: true, encoding: .utf8)
        let copy = await afterRestart.scan(now: now, agents: [.codex])
        let chart = await afterRestart.tokenActivity(for: .codex, in: copy)
        try check(copy.profiles[.codex]?.apiEstimate.dollars == original &&
                  copy.profiles[.codex]?.apiEstimate.retained == nil &&
                  chart.tokens.values.reduce(0,+) == 100, "the same request in a different live UUID wins once")
        try fm.removeItem(at: path)
        let both = await afterRestart.scan(now: now, agents: [.codex])
        try check(both.profiles[.codex]?.apiEstimate.retained?.tokens == 100, "two detached copies are deduplicated")
        let archive = root.appendingPathComponent("archived_sessions")
        try fm.createDirectory(at: archive, withIntermediateDirectories: true)
        try log.write(to: archive.appendingPathComponent(path.lastPathComponent), atomically: true, encoding: .utf8)
        let restored = await afterRestart.scan(now: now, agents: [.codex])
        try check(restored.profiles[.codex]?.apiEstimate.dollars == original &&
                  restored.profiles[.codex]?.apiEstimate.retained == nil && restored.sessions.count == 1,
                  "moving a session to an archive does not inflate the estimate")
        let restoredFile = archive.appendingPathComponent(path.lastPathComponent)
        let appended = log + "\n" + log.split(separator: "\n").last!
            .replacingOccurrences(of: #""total_token_usage":{"total_tokens":100"#,
                                  with: #""total_token_usage":{"total_tokens":200"#)
        try appended.write(to: restoredFile, atomically: true, encoding: .utf8)
        let extended = await afterRestart.scan(now: now, agents: [.codex])
        try check(extended.profiles[.codex]?.apiEstimate.dollars == 2 * original, "save newly observed requests")
        try log.write(to: restoredFile, atomically: true, encoding: .utf8)
        for index in [afterRestart, reader()] {
            let partial = await index.scan(now: now, agents: [.codex])
            let series = await index.tokenActivity(for: .codex, in: partial)
            try check(partial.profiles[.codex]?.apiEstimate.retained?.tokens == 100 &&
                      partial.profiles[.codex]?.apiEstimate.dollars == 2 * original &&
                      series.tokens.values.reduce(0,+) == 200, "a partial restore cannot discard a later request")
        }
        try appended.write(to: restoredFile, atomically: true, encoding: .utf8)
        let complete = await afterRestart.scan(now: now, agents: [.codex])
        try check(complete.profiles[.codex]?.apiEstimate.retained == nil &&
                  complete.profiles[.codex]?.apiEstimate.dollars == 2 * original, "full sync takes over retained counts")
        let pastWindow = await afterRestart.scan(now: now.addingTimeInterval(32 * 86400), agents: [.codex])
        try check(pastWindow.profiles[.codex]?.apiEstimate.dollars == nil, "retention never extends the rolling window")

        let ag = home.appendingPathComponent(".gemini/antigravity")
        let folders = ag.appendingPathComponent("conversations")
        try fm.createDirectory(at: folders, withIntermediateDirectories: true)
        let uuid = UUID().uuidString.lowercased()
        let summary = ag.appendingPathComponent("conversation_summaries.db")
        try database(summary, """
            CREATE TABLE conversation_summaries (conversation_id TEXT,title TEXT,workspace_uris TEXT,last_modified_time TEXT,project_id TEXT,parent_conversation_id TEXT);
            INSERT INTO conversation_summaries VALUES ('\(uuid)','private title','[]','\(timestamp)','project','');
            """)
        let agFile = folders.appendingPathComponent(uuid + ".db")
        let data = integer(1, 12) + integer(2, 90) + integer(3, 10) + string(11, "private-request")
        let metadata = field(8, integer(1, Int(now.timeIntervalSince1970))) + field(9, data)
        let gen = field(1, field(4, data) + string(19, "gemini-4-neon") + string(21, "Gemini Neon"))
        try database(agFile, """
            CREATE TABLE steps (idx INTEGER PRIMARY KEY, metadata BLOB);
            CREATE TABLE gen_metadata (idx INTEGER PRIMARY KEY, data BLOB);
            INSERT INTO steps VALUES (1,\(blob(metadata)));
            INSERT INTO gen_metadata VALUES (1,\(blob(gen)));
            """)
        let live = await reader().scan(now: now, agents: [.antigravity])
        guard let amount = live.profiles[.antigravity]?.apiEstimate.dollars else { throw CheckFailed("missing Antigravity quote") }
        try fm.removeItem(at: agFile)
        try database(summary, "DELETE FROM conversation_summaries;")
        let detached = await reader().scan(now: now, agents: [.antigravity])
        try check(detached.sessions.isEmpty && detached.profiles[.antigravity]?.apiEstimate.retained?.dollars == amount,
                  "a model-aware Antigravity receipt survives loss of both summary and body")
        let retained = UsageHistory(agent: .antigravity, root: ag, directory: history).directory
        let files = try fm.contentsOfDirectory(at: retained, includingPropertiesForKeys: nil).filter { $0.pathExtension == "plist" }
        guard let receipt = files.first, files.count == 1 else { throw CheckFailed("missing private usage receipt") }
        let obj = try PropertyListSerialization.propertyList(from: Data(contentsOf: receipt), format: nil)
        let description = receipt.lastPathComponent + String(describing: obj)
        try check(![uuid, "private-request", "private title", home.path, "quotas", "cursor", "source"].contains(where: description.contains),
                  "private usage storage excludes identifiers, user content, native paths and subscription data")
        try Data("broken".utf8).write(to: receipt)
        let corrupt = await reader().scan(now: now, agents: [.antigravity])
        try check(corrupt.profiles[.antigravity]?.apiEstimate.dollars == nil &&
                  corrupt.profiles[.antigravity]?.usageIndexIncomplete == true, "skip corrupt receipts and flag incomplete totals")
    }

    static func apiEstimates() throws {
        let now = Date(timeIntervalSince1970: 1_797_000_000)
        func request(_ model: String?, _ input: Int, _ cached: Int, _ output: Int, writes: Int? = nil) -> UsageEvent {
            UsageEvent(date: now, tokens: input + cached + output, requestID: nil, inputTokens: input,
                       cachedTokens: cached, outputTokens: output, cacheWriteTokens: writes, model: model)
        }
        var estimate = APIEstimate()
        var sol = APIEstimate()
        let shortSol = sol.add(request("gpt-6.1-sol", 20_000, 252_000, 10_000, writes: 1_000))
        let longSol = sol.add(request("GPT-6.1 Sol", 20_000, 252_001, 10_000, writes: 1_000))
        try check(abs((shortSol ?? 0) - 0.1657) < 1e-9 && abs((longSol ?? 0) - 0.2814002) < 1e-9 &&
                  sol.lines.map(\.id) == ["GPT-6.1 Sol"] && sol.unpricedRequests == 0,
                  "Sol 6.1 uses per-request input thresholds and separates cache reads from writes")
        let standard = request("gpt-6.2-sol", 20_000, 252_000, 10_000)
        let price = estimate.add(standard)
        try check(price == estimate.dollars, "history and overview must share the exact same per-request price")
        try check(abs((estimate.dollars ?? 0) - 0.1652) < 1e-9, "generated output must not trigger long-context rates")
        estimate.add(request("gpt-6.2-sol", 20_000, 252_001, 10_000))
        try check(abs((estimate.dollars ?? 0) - 0.4456002) < 1e-9,
                  "long contexts double input and cache rates and multiply output by 1.5 for only that request")
        estimate.add(request("Gemini 4 Neon (High)", 1000, 2000, 3000))
        estimate.add(request("Gemini Neon (Medium)", 1000, 2000, 3000))
        estimate.add(request("Gemini Carbon (High)", 1000, 2000, 3000))
        estimate.add(request("Gemini Helium (Low)", 1000, 2000, 3000))
        estimate.add(request("gemini-4-hydrogen-tiered-high", 1000, 2000, 3000))
        estimate.add(request("Claude Opus 5.5 (High)", 2000, 3000, 5000, writes: 1000))
        estimate.add(request("Claude Sonnet 5.5 (Medium)", 2000, 3000, 5000, writes: 1000))
        let neon = 0.0483, carbon = 0.0644, fast = 0.02415, opus = 0.1096, sonnet = 0.0548
        try check(estimate.pricedRequests == 9 && estimate.lines.count == 7 &&
                  estimate.lines.first(where: { $0.id == "Gemini Neon" })?.tokens == 12_000 &&
                  estimate.lines.contains(where: { $0.id == "Gemini Carbon" }) &&
                  estimate.lines.contains(where: { $0.id == "Gemini Helium" }) &&
                  estimate.lines.contains(where: { $0.id == "Gemini Hydrogen" }) &&
                  estimate.lines.contains(where: { $0.id == "Claude Opus 5.5" }) &&
                  abs((estimate.dollars ?? 0) - (0.4456002 + 2 * neon + carbon + 2 * fast + opus + sonnet)) < 1e-9,
                  "group new and legacy names under canonical model IDs and count cache writes only once")
        let total = estimate.dollars
        estimate.add(request(nil, 1, 2, 3))
        estimate.add(request("Gemini 4 Neon preview", 1, 2, 3))
        estimate.add(request("Gemini Neon preview", 1, 2, 3))
        estimate.add(request("gpt-6.2-sol", 1, 2, 3, writes: 2))
        estimate.add(UsageEvent(date: now, tokens: 10, requestID: nil, model: "gpt-6.3-astra"))
        estimate.add(UsageEvent(date: now, tokens: 10, requestID: nil, inputTokens: 8, cachedTokens: 3,
                                outputTokens: 2, model: "gpt-6.2-astra"))
        try check(estimate.unpricedRequests == 6 && estimate.unpricedTokens == 44 &&
                  estimate.unknownModelTokens == 18 && estimate.dollars == total,
                  "unknown prices and incomplete or inconsistent records remain unpriced")
        let restored = try JSONDecoder().decode(APIEstimate.self, from: JSONEncoder().encode(estimate))
        try check(restored.unknownModelTokens == 18 && restored.unpricedTokens == 44 && restored.pricedRequests == 9,
                  "The overview cache must preserve both reasons for excluded usage")
        try check(AntigravitySource.normalizedUsageLabel("Gemini 4 Neon (High)") == "Gemini Neon (High)" &&
                  AntigravitySource.normalizedUsageLabel("Gemini 4 Carbon (High)") == "Gemini Carbon (High)" &&
                  AntigravitySource.normalizedUsageLabel("Gemini 4 Hydrogen (Medium)") == "Gemini Hydrogen (Medium)" &&
                  AntigravitySource.normalizedUsageLabel("Gemini 4 Helium (Low)") == "Gemini Helium (Low)" &&
                  AntigravitySource.normalizedUsageLabel("Gemini 4 Neon preview") == "Gemini 4 Neon preview",
                  "normalize legacy Gemini 4 display names while preserving effort suffixes and unknown variants")

        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("concertino-estimate-" + UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        try fm.createDirectory(at: home, withIntermediateDirectories: true)

        let agDB = home.appendingPathComponent("ag-usage.db")
        let agNow = Int(now.timeIntervalSince1970)
        func agMeta(_ modelEnum: Int, _ req: String, input: Int) -> Data {
            let u = integer(1, modelEnum) + integer(2, input) + integer(3, 10) + integer(5, 20) + string(11, req)
            return field(1, integer(1, agNow - 60)) + field(8, integer(1, agNow - 30)) + field(9, u)
        }
        func agGen(_ modelEnum: Int, _ req: String, id: String, label: String) -> Data {
            field(1, field(4, integer(1, modelEnum) + string(11, req)) + string(19, id) + string(21, label))
        }
        try database(agDB, """
            CREATE TABLE steps (idx INTEGER PRIMARY KEY, metadata BLOB);
            CREATE TABLE gen_metadata (idx INTEGER PRIMARY KEY, data BLOB);
            INSERT INTO gen_metadata VALUES
              (1,\(blob(agGen(1532, "req-old", id: "gemini-4-neon", label: "Gemini 4 Neon (High)")))),
              (2,\(blob(agGen(1532, "req-new", id: "gemini-4-neon", label: "Gemini Neon (High)")))),
              (3,\(blob(agGen(1533, "req-a", id: "gemini-4-neon", label: "Gemini Neon (Medium)")))),
              (4,\(blob(agGen(1533, "req-b", id: "gemini-4-carbon", label: "Gemini Carbon (High)"))));
            INSERT INTO steps VALUES
              (1,\(blob(agMeta(1532, "req-old", input: 100)))),
              (2,\(blob(agMeta(1532, "req-missing-gen", input: 200)))),
              (3,\(blob(agMeta(1533, "req-ambiguous", input: 300))));
            """)
        let agMeter = try AntigravitySource.usage(in: ReadDatabase(agDB), includingModels: true)
        try check(agMeter.events.map(\.model) == ["Gemini Neon (High)", "Gemini Neon (High)", nil],
                  "normalize legacy labels, recover missing gen_metadata via unambiguous same-DB model enum, and skip ambiguous enums")
        let source = home.appendingPathComponent("rollout.jsonl")
        let session = Session(agent: .codex, uuid: UUID().uuidString, title: "Estimate", roots: [], updated: now,
                              archived: false, isChild: false, isSideChat: false, projectID: nil, sourceFile: source)
        let stamp = ISO8601DateFormatter().string(from: now)
        func usage(_ total: Int, cache: String) -> String {
            #"{"type":"event_msg","timestamp":"\#(stamp)","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":\#(total)},"last_token_usage":{"total_tokens":100,"input_tokens":90,"output_tokens":10\#(cache)}}}}"#
        }
        let lines = [
            #"{"type":"turn_context","payload":{"model":"gpt-6.2-sol"}}"#,
            usage(100, cache: #","cached_input_tokens":50"#), usage(200, cache: ""),
            #"{"type":"turn_context","payload":{}}"#, usage(300, cache: #","cached_input_tokens":50"#)
        ]
        try lines.joined(separator: "\n").write(to: source, atomically: true, encoding: .utf8)
        guard let fileStamp = UsageFileStamp(source) else { throw CheckFailed("missing test rollout") }
        let cache = ActivityFileCache(directory: home)
        let metering = try cache.read(session, stamp: fileStamp)
        var actual = APIEstimate()
        for event in metering.events { actual.add(event) }
        try check(actual.pricedRequests == 1 && actual.unpricedTokens == 200 && metering.events.first?.inputTokens == 40,
                  "do not fabricate missing cache reads or inherit the previous turn's model")
        let file = home.appendingPathComponent("codex-\(session.uuid).plist")
        var saved = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as! [String: Any]
        saved["codexMeteringVersion"] = 2
        try PropertyListSerialization.data(fromPropertyList: saved, format: .binary, options: 0).write(to: file)
        let prior = try Data(contentsOf: file)
        let calendarOnly = try cache.read(session, stamp: fileStamp, activityOnly: true)
        let after = try Data(contentsOf: file)
        try check(calendarOnly.events == metering.events && prior == after, "keep v2 totals when building the calendar")
        _ = try cache.read(session, stamp: fileStamp)
        let upgraded = try Data(contentsOf: file)
        try check(upgraded != prior, "re-read legacy details before pricing recent records")

        // A run of incremental records between two cumulative reports must
        // contribute once to both token counts and price estimates.
        let mixed: [Int?] = [100, nil, 100, 105, nil, 130, 130, 10, nil, 30]
        let counters = mixed.enumerated().map { i, value in
            let timestamp = ISO8601DateFormatter().string(from: now.addingTimeInterval(Double(i)))
            let total = value.map { #"{"total_tokens":\#($0)}"# } ?? "null"
            let last = i == 0 ? 100 : 10
            return #"{"type":"event_msg","timestamp":"\#(timestamp)","payload":{"type":"token_count","info":{"total_token_usage":\#(total),"last_token_usage":{"total_tokens":\#(last),"input_tokens":\#(last),"cached_input_tokens":0,"output_tokens":0}}}}"#
        }
        try ([lines[0]] + counters).joined(separator: "\n").write(to: source, atomically: true, encoding: .utf8)
        guard let mixedStamp = UsageFileStamp(source) else { throw CheckFailed("missing incremental rollout") }
        let counted = try cache.read(session, stamp: mixedStamp)
        var mixedPrice = APIEstimate()
        for event in counted.events { mixedPrice.add(event) }
        try check(counted.events.map(\.tokens) == [100, 10, 10, 10, 10, 10, 10] &&
                  mixedPrice.pricedRequests == 7 && mixedPrice.lines.first?.tokens == 160,
                  "carry the last-only baseline through repeats and counter resets")
        var legacy = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as! [String: Any]
        var oldMeter = legacy["metering"] as! [String: Any]
        var oldEvents = oldMeter["events"] as! [[String: Any]]
        oldEvents[3]["tokens"] = 30
        oldMeter["events"] = oldEvents
        legacy["metering"] = oldMeter
        for version in [2, 3] {
            legacy["codexMeteringVersion"] = version
            try PropertyListSerialization.data(fromPropertyList: legacy, format: .binary, options: 0).write(to: file)
            let refreshed = try cache.read(session, stamp: mixedStamp, activityOnly: version == 2)
            try check(refreshed.events == counted.events, "repair cached mixed counters without a source edit")
        }

        // Compare every incremental path with a clean parse. Include a cumulative
        // reset, pending deltas, an interrupted final line and an in-place edit.
        func verify(_ text: String, complete: Bool) throws -> Metering {
            try Data(text.utf8).write(to: source)
            guard let current = UsageFileStamp(source) else { throw CheckFailed("missing log") }
            let cached = try cache.read(session, stamp: current)
            let full = try CodexSource.usage(in: session)
            try check(cached.events == full.events && cached.quotas == full.quotas &&
                      cached.unattributed == full.unattributed && (cached.cursor != nil) == complete,
                      "resuming a changed log lost events or kept an unfinished line")
            return cached
        }
        let block = String(repeating: "x", count: 530_000)
        let prefix = [lines[0], #"{"type":"note","body":"\#(block)"}"#, counters[0], counters[1]]
            .joined(separator: "\n") + "\n"
        let initial = try verify(prefix, complete: true)
        let extended = prefix + counters.dropFirst(2).joined(separator: "\n") + "\n"
        let resumed = try verify(extended, complete: true)
        try check(initial.cursor?.pendingTokens == 10 && resumed.events == counted.events,
                  "an append must retain model and token baselines")
        let last = usage(130, cache: "")
        _ = try verify(extended + last.dropLast(3), complete: false)
        _ = try verify(extended + last + "\n", complete: true)
        let replaced = extended.replacingOccurrences(of: "gpt-6.2-sol", with: "gpt-6.3-astra") + last + "\n{}\n"
        let rewritten = try verify(replaced, complete: true)
        try check(rewritten.events.first?.model == "gpt-6.3-astra", "a longer rewrite must invalidate the old prefix")
        let short = try verify(counters[0] + "\n", complete: true)
        try check(short.events.count == 1 && short.events[0].model == nil, "truncation leaked previous usage")

        let firstDelta = #"{"type":"event_msg","timestamp":"\#(stamp)","payload":{"type":"token_count","info":{"last_token_usage":{"total_tokens":100}}}}"#
        let firstTotal = #"{"type":"event_msg","timestamp":"\#(stamp)","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":110}}}}"#
        try [firstDelta, firstTotal].joined(separator: "\n").write(to: source, atomically: true, encoding: .utf8)
        let incremental = try CodexSource.usage(in: session)
        try check(incremental.events.map(\.tokens) == [100, 10], "subtract initial increments from the first cumulative-only event")

        // The parent contributed 100 + 10. Neither event appears in the
        // fork's cached events, but the old parser used 100 as its baseline.
        var fork = session
        fork.created = now.addingTimeInterval(10)
        let forkTime = ISO8601DateFormatter().string(from: fork.created!)
        let afterFork = #"{"type":"event_msg","timestamp":"\#(forkTime)","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":120}}}}"#
        try [counters[0], counters[1], afterFork].joined(separator: "\n").write(to: source, atomically: true, encoding: .utf8)
        guard let forkStamp = UsageFileStamp(source) else { throw CheckFailed("missing fork rollout") }
        let fresh = try cache.read(fork, stamp: forkStamp)
        try check(fresh.events.map(\.tokens) == [10], "exclude inherited incremental usage")
        var priorFork = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as! [String: Any]
        var forkMeter = priorFork["metering"] as! [String: Any]
        var forkEvents = forkMeter["events"] as! [[String: Any]]
        forkEvents[0]["tokens"] = 20
        forkEvents[0]["requestID"] = "\(forkTime)/120/20"
        forkMeter["events"] = forkEvents
        priorFork["metering"] = forkMeter
        for version in [2, 3] {
            priorFork["codexMeteringVersion"] = version
            try PropertyListSerialization.data(fromPropertyList: priorFork, format: .binary, options: 0).write(to: file)
            let restored = try cache.read(fork, stamp: forkStamp, activityOnly: version == 2)
            try check(restored.events == fresh.events, "legacy forks can hide inherited deltas without a missing-total key")
        }

        let older = now.addingTimeInterval(-390 * 86_400)
        var a = TokenActivity(asOf: now), b = TokenActivity(asOf: now, earliestRecord: older)
        var seenA = Set<String>(), seenB = Set<String>()
        a.add([standard], seen: &seenA)
        b.add([request("Gemini 4 Neon", 1, 2, 3)], seen: &seenB)
        a.remaining(through: nil)
        b.markIncomplete(from: older, through: older)
        let day = Calendar.current.startOfDay(for: older)
        try check(a.combined(with: b)?.coverage(on: day) == .loading, "one loading calendar must keep the total provisional")
        b.remaining(through: nil)
        let combined = a.combined(with: b)
        try check(combined?.tokens[a.today] == 282_006 && combined?.coverage(on: day) == .incomplete &&
                  combined?.dates == b.dates && combined?.coverage(on: a.today) == .complete,
                  "combine daily counts, the longest history and each agent's coverage")
        var extreme = TokenActivity(asOf: now)
        extreme.add([UsageEvent(date: now, tokens: .max, requestID: nil)], seen: &seenA)
        extreme.remaining(through: nil)
        let overflow = extreme.combined(with: a)
        try check(overflow?.tokens[a.today] == .max && overflow?.coverage(on: a.today) == .incomplete,
                  "a damaged day cannot overflow the combined calendar")
        extreme.add([UsageEvent(date: now, tokens: 1, requestID: nil),
                     UsageEvent(date: older, tokens: -1, requestID: nil)], seen: &seenA)
        try check(extreme.tokens[a.today] == .max && extreme.coverage(on: a.today) == .incomplete &&
                  extreme.tokens[day] == nil && extreme.coverage(on: day) == .incomplete,
                  "invalid token counts must not crash the chart or produce negative usage")
        try check(a.combined(with: TokenActivity(asOf: now.addingTimeInterval(1))) == nil,
                  "never merge calendars from different scans")
    }

    static func restoredCodexRecords() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("concertino-records-" + UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        let codex = home.appendingPathComponent(".codex")
        let archives = codex.appendingPathComponent("archived_sessions")
        let activityCache = home.appendingPathComponent("activity")
        for folder in [archives, activityCache] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }

        let id = "00000000-0000-4000-8000-000000000001"
        let missingID = "00000000-0000-4000-8000-000000000002"
        let bodyName = "rollout-\(id).jsonl"
        let old = codex.appendingPathComponent("sessions/\(bodyName)")
        let moved = archives.appendingPathComponent(bodyName)
        let today = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_750_000_000))
        let now = today.addingTimeInterval(12 * 3600)
        let yesterday = now.addingTimeInterval(-86400)
        let stamp = ISO8601DateFormatter().string(from: yesterday)
        let padding = String(repeating: "x", count: 600)
        let meter = #"{"payload":{"info":{"total_token_usage":{"total_tokens":8210}},"rate_limits":{"primary":{"window_minutes":300,"used_percent":1},"secondary":{"window_minutes":10080,"used_percent":2}},"padding":"\#(padding)","type":"token_count"},"timestamp":"\#(stamp)","type":"event_msg"}"#
        let interrupted = #"{"payload":{"padding":"\#(padding)","type":"turn_aborted","turn_id":"fixture"},"type":"event_msg"}"#
        let message = #"{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Recovered reply"}]}}"#
        let header = #"{"type":"session_meta","payload":{"id":"\#(id)"}}"#
        try ([header, meter, interrupted, message].joined(separator: "\n") + "\n").write(to: moved, atomically: true, encoding: .utf8)
        let state = codex.appendingPathComponent("state_5.sqlite")
        let updated = Int(yesterday.timeIntervalSince1970)
        let older = Int(now.timeIntervalSince1970) - 6 * 86400
        try database(state, """
            CREATE TABLE threads (id TEXT,title TEXT,cwd TEXT,created_at INTEGER,updated_at INTEGER,rollout_path TEXT,source TEXT,archived INTEGER);
            INSERT INTO threads VALUES ('\(id)','Indexed title',\(sqlString(home.path)),\(updated-60),\(updated),\(sqlString(old.path)),'cli',0);
            INSERT INTO threads VALUES ('\(missingID)','Missing record',\(sqlString(home.path)),\(older),\(older),'/missing.jsonl','cli',0);
            """)

        let index = LocalIndex(home: home)
        let library = await index.scan(now: now)
        guard let session = library.sessions.first(where: { $0.uuid == id }),
              let profile = library.profiles[.codex],
              let fileStamp = UsageFileStamp(session.sourceFile) else { throw CheckFailed("restored record fixture") }
        let reply = try LocalIndex.messages(for: session)
        try check(session.sourceFile.resolvingSymlinksInPath().path == moved.resolvingSymlinksInPath().path &&
                  reply.map(\.text) == ["Recovered reply"],
                  "read the transcript at its current archive path")
        try check(session.title == "Indexed title" && session.archived && !session.canLink && session.updated == yesterday &&
                  session.roots.count == 1 && session.roots.first == canonicalRoot(home.path) && library.sessions.count == 2,
                  "recover the archive without replacing indexed metadata or duplicating the session")
        let didAbort = try CodexSource.recordedInterruption(in: session, turn: "fixture")
        try check(didAbort && profile.events.map(\.tokens) == [8210] && Set(profile.quotas.map(\.minutes)) == [300, 10080],
                  "decode late JSON fields in token_count and interruption events")
        let week = TokenActivity.lastSevenDays(through: now)[0]
        try check(profile.tokens(since: today, through: now, includingStart: true) == 0 &&
                  !profile.hasIncompleteUsage(since: today, through: now, includingStart: true) &&
                  profile.tokens(since: week, through: now, includingStart: true) == 8210 &&
                  profile.hasIncompleteUsage(since: week, through: now, includingStart: true),
                  "distinguish a verified zero today from a partial weekly total")

        struct LegacyActivityRecord: Encodable {
            let stamp: UsageFileStamp
            let source: URL
            let created: Date?
            let metering = Metering()
        }
        let legacy = LegacyActivityRecord(stamp: fileStamp, source: session.sourceFile, created: session.created)
        try PropertyListEncoder().encode(legacy).write(to: activityCache.appendingPathComponent("codex-\(id).plist"))
        let history = await LocalIndex(home: home, activityCacheDirectory: activityCache).tokenActivity(for: .codex, in: library)
        try check(history.tokens.values.reduce(0, +) == 8210 && history.coverage(on: today) == .complete && history.isIncomplete,
                  "re-read unversioned Codex usage caches and preserve window coverage")
    }

    static func codexUsageAfterIndexChanges() async throws {
        try await codexCounterReplay()
        try await olderCodexQuotaReport()
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("concertino-index-" + UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        let codex = home.appendingPathComponent(".codex")
        let sessions = codex.appendingPathComponent("sessions")
        try fm.createDirectory(at: sessions, withIntermediateDirectories: true)
        let uuid = UUID().uuidString.lowercased()
        let missingID = UUID().uuidString.lowercased()
        let rollout = sessions.appendingPathComponent("rollout-\(uuid).jsonl")
        let unreadable = sessions.appendingPathComponent("rollout-\(missingID).jsonl.zst")
        let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_750_000_000))
        let now = day.addingTimeInterval(3600)
        let iso = ISO8601DateFormatter()
        let earlierCreation = iso.string(from: day.addingTimeInterval(-2 * 86400))
        let earlierEvent = iso.string(from: now.addingTimeInterval(-86400))
        let laterEvent = iso.string(from: now.addingTimeInterval(-60))
        // Span multiple 64 KiB reads, with the last record ending at EOF.
        // The model must survive the lifetime of the buffer that supplied it.
        let padding = String(repeating: "x", count: 2 * 65536 + 17)
        let records = [
            #"{"type":"session_meta","payload":{"id":"\#(uuid)","timestamp":"\#(earlierCreation)"}}"#,
            #"{"type":"turn_context","payload":{"model":"fixture-model","extra":"\#(padding)"}}"#,
            #"{"type":"event_msg","timestamp":"\#(earlierEvent)","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":200}}}}"#,
            #"{"type":"event_msg","timestamp":"\#(laterEvent)","payload":{"extra":"\#(padding)","type":"token_count","info":{"total_token_usage":{"total_tokens":330}}}}"#
        ]
        try records.joined(separator: "\n").write(to: rollout, atomically: true, encoding: .utf8)
        let index = LocalIndex(home: home)
        let before = await index.scan(now: now)
        try check(before.profiles[.codex]?.events.map(\.tokens) == [200, 130], "count both available Codex events before SQLite metadata arrives")
        try check(before.profiles[.codex]?.events.compactMap(\.model) == ["fixture-model", "fixture-model"],
                  "carry context across large records and a final line without a newline")
        if var source = before.sessions.first {
            for suffix in ["jsonl", "jsonl.zst"] {
                let special = home.appendingPathComponent("special." + suffix)
                try check(mkfifo(special.path, 0o600) == 0, "create a non-regular rollout fixture")
                source.sourceFile = special
                do {
                    _ = try CodexSource.usage(in: source)
                    throw CheckFailed("A FIFO was read as a Codex rollout")
                } catch SourceError.unavailable(let message) {
                    try check(message.contains("regular file"), "reject special files before reading or launching zstd")
                }
            }
            if let zstd = ["/usr/bin/zstd", "/opt/homebrew/bin/zstd", "/usr/local/bin/zstd"].first(where: fm.isExecutableFile(atPath:)) {
                let compressed = home.appendingPathComponent("working.jsonl.zst")
                let compressor = Process()
                compressor.executableURL = URL(fileURLWithPath: zstd)
                compressor.arguments = ["-q", "-o", compressed.path, rollout.path]
                try compressor.run()
                compressor.waitUntilExit()
                try check(compressor.terminationStatus == 0, "write compressed rollout fixture")
                source.sourceFile = compressed
                let decoded = try CodexSource.usage(in: source)
                try check(decoded.events == before.profiles[.codex]?.events,
                          "compressed and plain multi-buffer records must retain identical usage")
            }
        } else { throw CheckFailed("missing source for file-reader regression") }

        let stale = Int(now.timeIntervalSince1970) - 10 * 86400
        try Data("invalid compressed rollout".utf8).write(to: unreadable)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-30)], ofItemAtPath: unreadable.path)
        try database(codex.appendingPathComponent("state_5.sqlite"), """
            CREATE TABLE threads (id TEXT,title TEXT,cwd TEXT,created_at INTEGER,updated_at INTEGER,rollout_path TEXT,source TEXT);
            INSERT INTO threads VALUES ('\(uuid)','New metadata',\(sqlString(home.path)),\(Int(day.timeIntervalSince1970)),\(Int(now.timeIntervalSince1970)),\(sqlString(rollout.path)),'cli');
            INSERT INTO threads VALUES ('\(missingID)','Unreadable',\(sqlString(home.path)),\(stale),\(stale),\(sqlString(unreadable.path)),'cli');
            """)
        let after = await index.scan(now: now)
        // A stale view can request the calendar after the scan has refreshed the cache.
        let oldCalendar = await index.tokenActivity(for: .codex, in: before)
        let calendar = await index.tokenActivity(for: .codex, in: after)
        try check(after.sessions.first(where: { $0.uuid == uuid })?.created == day &&
                  after.profiles[.codex]?.events.map(\.tokens) == [130] &&
                  oldCalendar.tokens.values.reduce(0, +) == 330 && calendar.tokens.values.reduce(0, +) == 130,
                  "refresh the cutoff and both runtime caches when Codex enriches unchanged rollout metadata")
        try check(after.profiles[.codex]?.hasIncompleteUsage(since: day, through: now, includingStart: true) == true &&
                  calendar.coverage(on: day) == .incomplete,
                  "mark today's coverage incomplete when a recently written rollout fails to load despite a stale index")
    }

    private static func olderCodexQuotaReport() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        let directory = home.appendingPathComponent(".codex/sessions")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let observed = now.addingTimeInterval(-10 * 86400), reset = now.addingTimeInterval(20 * 86400)
        let monthly = #"{"window_minutes":43200,"used_percent":25.5,"resets_at":\#(Int(reset.timeIntervalSince1970))}"#
        let weekly = #"{"window_minutes":10080,"used_percent":80}"#
        func report(_ date: Date, _ primary: String, _ secondary: String) throws {
            let id = UUID().uuidString.lowercased(), stamp = ISO8601DateFormatter().string(from: date)
            let file = directory.appendingPathComponent("rollout-\(id).jsonl")
            let header = #"{"type":"session_meta","payload":{"id":"\#(id)","timestamp":"\#(stamp)"}}"#
            let row = #"{"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"primary":\#(primary),"secondary":\#(secondary)}}}"#
            try (header + "\n" + row).write(to: file, atomically: true, encoding: .utf8)
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        }
        try report(observed.addingTimeInterval(-86400), weekly, "null")
        try report(observed, monthly, "null")
        func scanner() -> LocalIndex { LocalIndex(home: home, activityCacheDirectory: home.appendingPathComponent("cache")) }
        let reader = scanner()
        for index in [reader, scanner()] {
            let result = await index.scan(now: now, agents: [.codex])
            let profile = result.profiles[.codex]
            try check(profile?.quotas == [Quota(minutes: 43200, usedPercent: 25.5, resets: reset, observed: observed)] &&
                      profile?.quotaReportDate == observed && profile?.quotaChanges.isEmpty == true,
                      "keep a ten-day-old monthly report with its actual age outside the seven-day calibration interval")
        }
        let cleared = observed.addingTimeInterval(86400)
        try report(cleared, "null", "null")
        let empty = await reader.scan(now: now, agents: [.codex])
        try check(empty.profiles[.codex]?.quotaReportDate == cleared && empty.profiles[.codex]?.quotas.isEmpty == true,
                  "an explicit empty report outside the calibration interval still supersedes the older month")
    }

    private static func codexCounterReplay() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let root = home.appendingPathComponent(".codex")
        let folder = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = UUID().uuidString.lowercased(), file = folder.appendingPathComponent("rollout-\(id).jsonl")
        let start = Date(timeIntervalSince1970: 1_750_000_000), now = start.addingTimeInterval(60)
        let iso = ISO8601DateFormatter()
        func stamp(_ i: Int) -> String { iso.string(from: start.addingTimeInterval(Double(i))) }
        func line(_ i: Int, _ total: Int?, _ last: Int) -> String {
            let cumulative = total.map { #"{"total_tokens":\#($0)}"# } ?? "null"
            return #"{"timestamp":"\#(stamp(i))","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":\#(cumulative),"last_token_usage":{"total_tokens":\#(last)}}}}"#
        }
        func write(_ lines: [String]) throws {
            try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        }
        let first = line(1, 100, 100), increment = line(2, nil, 10)
        let prefix = [#"{"type":"session_meta","payload":{"id":"\#(id)","timestamp":"\#(stamp(0))"}}"#, first, increment]
        let middle = line(2, 120, 20), closing = line(3, 140, 20)
        let gapHistory = home.appendingPathComponent("gap-history")
        for body in [[first, middle, closing], [first, closing], [first, closing], [first, middle, closing]] {
            try write([prefix[0]] + body)
            let reader = LocalIndex(home: home, usageHistoryDirectory: gapHistory)
            let result = await reader.scan(now: now, agents: [.codex])
            let calendar = await reader.tokenActivity(for: .codex, in: result)
            let reloaded = await LocalIndex(home: home, usageHistoryDirectory: gapHistory).tokenActivity(for: .codex, in: result)
            try check(result.profiles[.codex]?.events.map(\.tokens) == [100, 20, 20] &&
                      result.profiles[.codex]?.retainedEvents.count == (body.count == 2 ? 1 : 0) &&
                      calendar.tokens.values.reduce(0, +) == 140 && reloaded.tokens == calendar.tokens,
                      "a missing interior request must not be counted twice inside the next cumulative difference")
        }
        try write(prefix)
        let cache = home.appendingPathComponent("cache")
        let history = home.appendingPathComponent("history")
        func reader() -> LocalIndex { LocalIndex(home: home, activityCacheDirectory: cache, usageHistoryDirectory: history) }
        let index = reader()
        let initial = await index.scan(now: now, agents: [.codex])
        guard let session = initial.sessions.first else { throw CheckFailed("missing counter fixture") }
        // A pre-fix cache double-applied the replayed increment to the next total.
        var prior = [UsageEvent(date: start.addingTimeInterval(3), tokens: 10, requestID: "\(stamp(3))/130/10")]
        UsageHistory.deidentify(&prior)
        try UsageHistory(agent: .codex, root: root, directory: history).remember(prior, for: id, onlyIfNew: false)
        let rows = prefix + [increment, line(3, 130, 20), first, line(4, 140, 10), line(5, 10, 10), line(5, 20, 10)]
        try write(rows)
        let clean = try CodexSource.usage(in: session)
        try check(clean.events.map(\.tokens) == [100, 10, 20, 10, 10, 10],
                  "ignore replays before advancing counters, but keep a real reset and equal requests at distinct totals")
        for scan in [index, reader()] {
            let result = await scan.scan(now: now, agents: [.codex])
            let activity = await scan.tokenActivity(for: .codex, in: result)
            try check(result.profiles[.codex]?.recordedWeekTokens == 160 &&
                      result.profiles[.codex]?.retainedEvents.isEmpty == true &&
                      activity.tokens.values.reduce(0, +) == 160,
                      "a cached prefix and corrected historical increment must agree with a clean replay")
        }
        let millis = Int(start.timeIntervalSince1970) * 1000
        try database(root.appendingPathComponent("state_9.sqlite"), """
            CREATE TABLE threads (id TEXT, title TEXT, cwd TEXT, created_at_ms INTEGER, updated_at_ms INTEGER, rollout_path TEXT, source TEXT);
            INSERT INTO threads VALUES ('\(id)','Fork',\(sqlString(home.path)),\(millis + 1500),\(millis + 59001),\(sqlString(file.path)),'cli');
            """)
        let fork = await index.scan(now: now, agents: [.codex])
        let linked = CodexSource.session(uuid: id, at: root)
        try check(linked?.created == start.addingTimeInterval(1.5) &&
                  linked?.updated == fork.sessions.first?.updated && fork.profiles[.codex]?.recordedWeekTokens == 60,
                  "a millisecond cutoff must exclude the parent's earlier usage from live and remembered counts")
        let next = #"{"timestamp":"\#(stamp(6))","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":35}}}}"#
        try write(rows + [first, next])
        let appended = await index.scan(now: now, agents: [.codex])
        try check(appended.profiles[.codex]?.recordedWeekTokens == 75,
                  "appending a replay of the parent's hidden counter must not change the fork's baseline")
        try write(prefix)
        let partial = await reader().scan(now: now, agents: [.codex])
        try check(partial.profiles[.codex]?.recordedWeekTokens == 75 &&
                  partial.profiles[.codex]?.retainedEvents.map(\.tokens).sorted() == [10, 10, 10, 15, 20],
                  "missing requests survive a partial restore without bringing back parent usage")

        let invalid = line(2, 1, 1).replacingOccurrences(of: #""total_tokens":1"#, with: #""total_tokens":true"#)
        let split = line(4, 240, 100).replacingOccurrences(of: #""total_tokens":100"#,
            with: #""total_tokens":100,"input_tokens":90,"cached_input_tokens":10,"output_tokens":60"#)
        try write([first, invalid, line(3, 140, 40), split])
        let damaged = try CodexSource.usage(in: session)
        try check(damaged.invalidUsage == true && damaged.events.map(\.tokens) == [100, 40, 100] &&
                  damaged.events.last?.inputTokens == nil && damaged.events.last?.outputTokens == nil,
                  "booleans cannot reset counters and an inconsistent breakdown cannot override the measured total")
    }

    static func portableHistory() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("Fixture 用户 " + UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        let now = ISO8601DateFormatter().date(from: "2025-05-14T01:05:00Z")!
        let first = await LocalIndex(home: home).scan(now: now)
        try check(first.sessions.isEmpty && first.profiles.values.allSatisfy { !$0.available && $0.issues.isEmpty },
                  "a clean account without either agent should not look broken")
        try check(LocalIndex.codexDirectory(home: home, override: "").path == home.appendingPathComponent(".codex").path,
                  "an empty override must not select the process working directory")
        let codex = LocalIndex.codexDirectory(home: home, override: "~/Local data")
        try check(codex.path == home.appendingPathComponent("Local data").path, "expand CODEX_HOME against the selected home")
        let explicit = "/private/tmp/Fixture user/.codex"
        try check(LocalIndex.codexDirectory(home: home, override: explicit).path == explicit,
                  "preserve an explicit CODEX_HOME when handing off to another process")
        let sessions = codex.appendingPathComponent("sessions")
        try fm.createDirectory(at: sessions, withIntermediateDirectories: true)
        let cache = home.appendingPathComponent("cache")
        let reader = LocalIndex(home: home, codexHome: codex, activityCacheDirectory: cache)
        let file = sessions.appendingPathComponent("示例.jsonl.zst")
        // Two independent Zstandard frames. The model record spans three output
        // buffers, and a final token_count has no newline. No compressor required.
        let bytes = Data(base64Encoded: """
            KLUv/QRYHQMAMscXGnA3buivoRF4w6MpyADTDzkZjCgde0o/1hQBgMPhgszNXM2AUTyJp2T5vjF+rtl6J2
            7YQOhwapUJC21GQikMGicpMrNSU9D3aj3ZKz4KCLcT59dsYDiWc+2+74a8JwEAXdKpxyi1L/0EWDwCALQD
            eyJ0eXBlIjoidHVybl9jb250ZXh0IiwicGF5bG9hZCI6eyJtb2RlbCI6ImZpeHR1cmVkZGluZyI6ImECAL
            3/uHwECAoKVQMAosUTGYA5bdqw0cReBrNdJHeekVG/XayjwMFK9ATd3XbcUyaYlmNAXn7ivgRVbs667OBo
            FlZQdVZnVOAwCqQKxMp+PyDklEjhmycJHdZEJKD7GAYAOLv+5xj9D5GwzP4QZcn9ELV0/R6wAdXklmY=
            """, options: .ignoreUnknownCharacters)!
        try bytes.write(to: file)
        let id = "7241daaa-185f-462b-ae16-80de8a577fa4"
        let before = await reader.scan(now: now)
        try check(before.sessions.map(\.uuid) == [id] && before.profiles[.codex]?.events.first?.tokens == 42
                  && before.profiles[.codex]?.events.first?.model == "fixture", "offline compressed CLI-only import")
        guard let compressed = before.sessions.first else { throw CheckFailed("missing compressed session") }
        try compressed.verifyCodexTranscriptIdentity()
        _ = try TranscriptSnapshot.load(compressed)
        let stale = Session(agent: .codex, uuid: UUID().uuidString.lowercased(), title: "Old index entry",
                            roots: [], updated: now, archived: false, isChild: false, isSideChat: false,
                            projectID: nil, sourceFile: file)
        try rejectConflictingTranscript(stale)
        let damaged = sessions.appendingPathComponent("broken.jsonl.zst")
        try Data([1, 2, 3]).write(to: damaged)
        let partial = await reader.scan(now: now)
        try check(partial.profiles[.codex]?.usageIndexIncomplete == true && partial.profiles[.codex]?.events.map(\.tokens) == [42],
                  "an unreadable archive must flag coverage without hiding valid siblings")
        try fm.removeItem(at: damaged)
        let state = codex.appendingPathComponent("state_12.sqlite")
        let millis = Int(now.timeIntervalSince1970) * 1000
        try database(state, """
            CREATE TABLE projects (id TEXT);
            INSERT INTO projects VALUES ('one');
            CREATE TABLE project_roots (project_id TEXT, path TEXT);
            INSERT INTO project_roots VALUES ('one', \(sqlString(home.path)));
            CREATE TABLE threads (id TEXT, name TEXT, cwd TEXT, created_at_ms INTEGER, updated_at_ms INTEGER, rollout_path TEXT, source TEXT, project_id TEXT);
            INSERT INTO threads VALUES ('\(id)', 'From the index', \(sqlString(home.path)), \(millis - 300000), \(millis), 'sessions/示例.jsonl', 'cli', 'one');
            """)
        let migrated = await reader.scan(now: now)
        let linked = CodexSource.session(uuid: id, at: codex)
        try check(migrated.sessions.count == 1 && migrated.sessions.first?.title == "From the index" &&
                  migrated.sessions.first?.updated == now && migrated.projects.count == 1 &&
                  linked?.sourceFile.path == file.path && linked?.title == "From the index" &&
                  migrated.profiles[.codex]?.usageIndexIncomplete == false, "relative archives and migrated SQL schemas must agree for scans and links")
        if geteuid() != 0 {
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
            let revoked = await reader.scan(now: now)
            let cold = await LocalIndex(home: home, codexHome: codex, activityCacheDirectory: cache).scan(now: now)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            try check([revoked, cold].allSatisfy { $0.profiles[.codex]?.events.isEmpty == true &&
                      $0.profiles[.codex]?.issues.isEmpty == false }, "both memory and disk caches must respect revoked file access")
        }
        try Data(bytes.dropLast()).write(to: file)
        let truncated = await reader.scan(now: now)
        try check(truncated.profiles[.codex]?.events.isEmpty == true && truncated.profiles[.codex]?.issues.isEmpty == false,
                  "never cache a valid-looking prefix when the last frame is truncated")
        try bytes.write(to: file)
        if geteuid() != 0 {
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: codex.path)
            let denied = await reader.scan(now: now)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: codex.path)
            try check(denied.profiles[.codex]?.usageIndexIncomplete == true && denied.sessions.isEmpty,
                      "a denied source is distinct from an uninstalled one")
        }
        let recovered = await reader.scan(now: now)
        try check(recovered.profiles[.codex]?.issues.isEmpty == true && recovered.profiles[.codex]?.events.map(\.tokens) == [42],
                  "restore the history after access returns without restarting")
        let invalid = sessions.appendingPathComponent("bad-counter.jsonl")
        let stamp = "2025-05-14T01:00:00Z"
        let records = ["{\"type\":\"session_meta\",\"timestamp\":\"\(stamp)\",\"payload\":{\"id\":\"\(UUID().uuidString.lowercased())\"}}"] +
            [Int.max, -1, 12].map { count in
                #"{"type":"event_msg","timestamp":"\#(stamp)","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":\#(count)}}}}"#
            }
        try Data(records.joined(separator: "\n").utf8).write(to: invalid)
        let cleaned = await reader.scan(now: now)
        try check(cleaned.profiles[.codex]?.events.map(\.tokens).sorted() == [12, 42] &&
                  cleaned.profiles[.codex]?.issues.isEmpty == false,
                  "invalid counters must not overflow or displace a valid event or session")
        let pipe = home.appendingPathComponent("pipe.db")
        try check(mkfifo(pipe.path, 0o600) == 0 && (try? ReadDatabase(pipe)) == nil, "reject a non-regular database before opening it")
        let ag = home.appendingPathComponent(".gemini/antigravity-cli")
        try fm.createDirectory(at: ag, withIntermediateDirectories: true)
        try database(ag.appendingPathComponent("conversation_summaries.db"), """
            CREATE TABLE conversation_summaries (conversation_id TEXT, last_modified_time INTEGER);
            INSERT INTO conversation_summaries VALUES ('\(id)', \(millis));
            """)
        let other = AntigravitySource.index(at: home.appendingPathComponent(".gemini/antigravity"))
        try check(other.sessions.first?.updated == now && other.sessions.first?.roots.isEmpty == true,
                  "an index without workspace metadata must retain the original timestamp")
    }

    static func adapters() async throws {
        try await portableHistory()
        try await restoredCodexRecords()
        try await codexUsageAfterIndexChanges()
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("concertino-check-" + UUID().uuidString)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let sqlNow = Int(now.timeIntervalSince1970)
        let iso = ISO8601DateFormatter()
        let one = "00000000-0000-4000-8000-000000000001"
        let two = "00000000-0000-4000-8000-000000000002"
        let folder = home.appendingPathComponent("A '目录' #1")
        let alias = home.appendingPathComponent("alias")
        let codex = home.appendingPathComponent(".codex/sessions")
        let ag = home.appendingPathComponent(".gemini/antigravity")
        let agFiles = ag.appendingPathComponent("conversations")
        for path in [folder, codex, agFiles] { try fm.createDirectory(at: path, withIntermediateDirectories: true) }
        try fm.createSymbolicLink(at: alias, withDestinationURL: folder)
        let rollout = codex.appendingPathComponent("rollout-" + one + ".jsonl")
        func line(_ offset: Int, _ payload: String) -> String {
            let date = iso.string(from: now.addingTimeInterval(Double(offset)))
            return #"{"timestamp":"\#(date)","type":"event_msg","payload":\#(payload)}"#
        }
        func meter(_ offset: Int, total: Int, last: Int) -> String {
            line(offset, #"{"type":"token_count","info":{"total_token_usage":{"total_tokens":\#(total)},"last_token_usage":{"total_tokens":\#(last)}}}"#)
        }
        let limits = #"{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","primary":{"window_minutes":10080,"used_percent":19,"resets_at":1750001000}}}"#
        let bothWindows = #"{"type":"token_count","rate_limits":{"primary":{"window_minutes":300,"used_percent":0},"secondary":{"window_minutes":10080,"used_percent":18}}}"#
        let weekStart = TokenActivity.lastSevenDays(through: now)[0]
        let cutoff = Int(weekStart.timeIntervalSince(now))
        let priceStart = Calendar.current.date(byAdding: .day, value: -29, to: Calendar.current.startOfDay(for: now))!
        let priceCutoff = Int(priceStart.timeIntervalSince(now))
        let log = [meter(priceCutoff - 1, total: 10, last: 10), meter(priceCutoff, total: 50, last: 40),
                   meter(cutoff - 1, total: 100, last: 50), meter(cutoff, total: 160, last: 60),
                   meter(-18000, total: 180, last: 20), meter(-3600, total: 205, last: 25),
                   meter(-3500, total: 205, last: 25), line(-3450, bothWindows), line(-3400, limits),
                   line(-3300, #"{"type":"user_message","message":"question"}"#),
                   #"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"question"}]}}"#,
                   #"{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"answer"}]}}"#,
                   meter(45, total: 215, last: 10)]
        try (log.joined(separator: "\n") + "\n").write(to: rollout, atomically: true, encoding: .utf8)
        try database(codex.deletingLastPathComponent().appendingPathComponent("state_5.sqlite"), """
            CREATE TABLE threads (id TEXT,title TEXT,cwd TEXT,created_at INTEGER,updated_at INTEGER,rollout_path TEXT,source TEXT);
            CREATE TABLE projects (id TEXT PRIMARY KEY);
            CREATE TABLE project_roots (project_id TEXT,path TEXT,position INTEGER);
            INSERT INTO projects VALUES ('registered');
            INSERT INTO project_roots VALUES ('registered',\(sqlString(alias.path)),0);
            INSERT INTO threads VALUES ('\(one)','Codex sample',\(sqlString(alias.path)),\(sqlNow + priceCutoff - 60),\(sqlNow),\(sqlString(rollout.path)),'cli');
            ALTER TABLE threads ADD COLUMN model TEXT;
            ALTER TABLE threads ADD COLUMN reasoning_effort TEXT;
            UPDATE threads SET model='gpt-6.3-astra', reasoning_effort='persistent';
            """)
        let projectsDir = home.appendingPathComponent(".gemini/config/projects")
        try fm.createDirectory(at: projectsDir, withIntermediateDirectories: true)
        let registration = projectsDir.appendingPathComponent("project.json")
        let agProject: [String: Any] = ["id": "project A", "projectResources": ["resources": [["folderUri": folder.absoluteString]]]]
        try JSONSerialization.data(withJSONObject: agProject).write(to: registration)
        let uri = String(decoding: try JSONEncoder().encode([folder.absoluteString]), as: UTF8.self)
        let agIndex = ag.appendingPathComponent("conversation_summaries.db")
        try database(agIndex, """
            CREATE TABLE conversation_summaries (conversation_id TEXT,title TEXT,workspace_uris TEXT,last_modified_time TEXT,project_id TEXT,parent_conversation_id TEXT);
            INSERT INTO conversation_summaries VALUES ('\(two)','Antigravity sample',\(sqlString(uri)),'\(iso.string(from: now))','project A','');
            CREATE VIRTUAL TABLE conversations_fts USING fts5(conversation_id UNINDEXED, archived UNINDEXED, body);
            INSERT INTO conversations_fts VALUES ('\(two)',1,'first chunk'), ('\(two)',1,'second chunk');
            """)
        let agFile = agFiles.appendingPathComponent(two + ".db")
        func stepMetadata(input: Int) -> Data {
            let usage = integer(2, input) + integer(3, 20) + integer(4, 5) + integer(5, 30) + integer(9, 10) + string(11, "synthetic-response")
            return field(1, integer(1, sqlNow - 3600)) + field(8, integer(1, sqlNow - 3500)) + field(9, usage)
        }
        let metadata = stepMetadata(input: 100)
        let user = field(19, field(3, string(1, "prompt text")))
        let response = field(20, string(8, "") + string(1, "reply") + string(3, "internal fixture value"))
        try database(agFile, """
            CREATE TABLE steps (idx INTEGER PRIMARY KEY, metadata BLOB, step_payload BLOB);
            INSERT INTO steps VALUES (0,\(blob(metadata)),\(blob(user)));
            INSERT INTO steps VALUES (1,\(blob(metadata)),\(blob(response)));
            """)
        // A real CLI session can be registered twice while only the CLI has the full body.
        let cliRoot = home.appendingPathComponent(".gemini/antigravity-cli")
        let cliFiles = cliRoot.appendingPathComponent("conversations")
        try fm.createDirectory(at: cliFiles, withIntermediateDirectories: true)
        try fm.copyItem(at: agIndex, to: cliRoot.appendingPathComponent("conversation_summaries.db"))
        let cliBody = cliFiles.appendingPathComponent(two + ".db")
        try fm.moveItem(at: agFile, to: cliBody)
        let linkedURI = "concertino://session/antigravity/" + two
        let cliOnly = try SessionLinkReader.read(linkedURI, home: home)
        try check(cliOnly.messages.map(\.text) == ["prompt text", "reply"], "read CLI transcript behind a desktop summary")
        try fm.copyItem(at: cliBody, to: agFile)
        try database(agFile, "DELETE FROM steps WHERE idx = 1")
        let duplicateLibrary = await LocalIndex(home: home).scan(now: now)
        try check(duplicateLibrary.projects.flatMap(\.sessions).filter { $0.uuid == two }.count == 1 &&
                  duplicateLibrary.sessions.first { $0.uuid == two }?.sourceFile == cliBody,
                  "duplicate native summaries produce one row with the complete transcript")
        let duplicatePage = try SessionLinkReader.read(linkedURI, home: home)
        try check(duplicatePage.totalMessages == 2, "a stale desktop body cannot hide a newer CLI reply")
        try fm.removeItem(at: agFile)
        try fm.copyItem(at: cliBody, to: agFile)
        for summary in [agIndex, cliRoot.appendingPathComponent("conversation_summaries.db")] {
            try database(summary, "ALTER TABLE conversation_summaries ADD COLUMN app_data_dir TEXT DEFAULT 'antigravity';")
        }
        let mirrorTail = field(20, string(1, "Unrelated mirror tail"))
        do {
            for file in [agFile, cliBody] { try fm.setAttributes([.modificationDate: now], ofItemAtPath: file.path) }
            let (tied, tie) = AntigravitySource.index(at: ag, reusing: [:])
            try check(tied.sessions.first?.sourceFile == agFile && tie[two]?.useAlternate == false,
                      "cache the native body when both step and timestamp tie")
            try database(cliBody, "DELETE FROM steps WHERE idx=1")
            let (leading, lead) = AntigravitySource.index(at: ag, reusing: tie)
            try check(leading.sessions.first?.sourceFile == agFile && lead[two]?.useAlternate == false &&
                      lead[two]?.alternate != tie[two]?.alternate, "cache a native lead against the revised mirror")
            let (_, unchanged) = AntigravitySource.index(at: ag, reusing: lead)
            try database(cliBody, """
                INSERT INTO steps VALUES (1,NULL,\(blob(response))), (2,NULL,\(blob(mirrorTail)));
                """)
            let (synced, advanced) = AntigravitySource.index(at: ag, reusing: unchanged)
            try check(unchanged[two]?.useAlternate == false && advanced[two]?.useAlternate == true &&
                      synced.sessions.first?.sourceFile == cliBody && synced.sessions.first?.meteringFile == agFile,
                      "an advancing mirror invalidates a cached native lead while retaining complete usage")
            try database(cliBody, "ALTER TABLE steps RENAME TO unavailable")
            let (fallback, failed) = AntigravitySource.index(at: ag, reusing: advanced)
            try check(fallback.sessions.first?.sourceFile == agFile && failed[two] == nil,
                      "a failed rank lookup must never cache a native lead")
            try database(cliBody, "ALTER TABLE unavailable RENAME TO steps")
        }
        try database(cliBody, "DELETE FROM steps; INSERT INTO steps VALUES (500,NULL,\(blob(mirrorTail))); ")
        let partialMirrorIndex = LocalIndex(home: home)
        let partialMirrorLibrary = await partialMirrorIndex.scan(now: now)
        let original = try SessionLinkReader.read(linkedURI, home: home)
        let originalRef = ReplyReference(sessionID: "antigravity/" + two, message: Message(id: 1, isUser: false, text: "reply")).token
        let anchored = try SessionLinkReader.read(linkedURI, replyRef: originalRef, home: home)
        let partialMirrorCalendar = await partialMirrorIndex.tokenActivity(for: .antigravity, in: partialMirrorLibrary)
        try check(original.messages.map(\.text) == ["prompt text", "reply"] && anchored.messages.map(\.text) == ["reply"] &&
                  partialMirrorLibrary.profiles[.antigravity]?.events.map(\.tokens) == [155] &&
                  partialMirrorCalendar.tokens.values.reduce(0, +) == 155,
                  "a partial higher-ranked mirror leaves the original transcript, reply reference and usage intact")

        try database(cliBody, "INSERT INTO steps VALUES (100,NULL,\(blob(user))), (101,NULL,\(blob(response))); ")
        for file in [agFile, cliBody] { try fm.setAttributes([.modificationDate: now], ofItemAtPath: file.path) }
        let completeMirrorLibrary = await partialMirrorIndex.scan(now: now)
        let expanded = try SessionLinkReader.read(linkedURI, home: home)
        let completeMirrorCalendar = await LocalIndex(home: home, activityCacheDirectory: home.appendingPathComponent("mirror-cache"))
            .tokenActivity(for: .antigravity, in: completeMirrorLibrary)
        try check(expanded.messages.map(\.text) == ["prompt text", "reply", "Unrelated mirror tail"] &&
                  completeMirrorLibrary.sessions.first { $0.uuid == two }?.sourceFile == cliBody &&
                  completeMirrorLibrary.profiles[.antigravity]?.events.map(\.tokens) == [155] &&
                  completeMirrorCalendar.tokens.values.reduce(0, +) == 155,
                  "a complete advanced mirror can add text while metering still uses the covered source")
        let reused = await partialMirrorIndex.scan(now: now, agents: [.antigravity])
        try check(reused.sessions.first?.sourceFile == cliBody && reused.sessions.first?.meteringFile == agFile,
                  "a repeated scan must retain separate transcript and metering choices")
        let before = UsageFileStamp(agFile)
        let changedReply = field(20, string(8, "") + string(1, "Reply") + string(3, "internal fixture value"))
        let changedUsage = stepMetadata(input: 101)
        try database(cliBody, "UPDATE steps SET step_payload=\(blob(changedReply)) WHERE idx=101")
        try database(agFile, "UPDATE steps SET metadata=\(blob(changedUsage))")
        for file in [agFile, cliBody] { try fm.setAttributes([.modificationDate: now], ofItemAtPath: file.path) }
        let after = UsageFileStamp(agFile)
        let revised = await partialMirrorIndex.scan(now: now, agents: [.antigravity])
        try check(before?.file == after?.file && before?.size == after?.size && before != after &&
                  revised.sessions.first?.sourceFile == agFile && revised.profiles[.antigravity]?.events.map(\.tokens) == [156],
                  "same-size, same-mtime edits must invalidate both the mirror choice and its usage")
        do {
            var writer: OpaquePointer?
            try check(sqlite3_open(cliBody.path, &writer) == SQLITE_OK, "open the mirror WAL")
            defer { sqlite3_close(writer) }
            try check(sqlite3_exec(writer, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;", nil, nil, nil) == SQLITE_OK,
                      "start a live mirror WAL")
            _ = await partialMirrorIndex.scan(now: now, agents: [.antigravity])
            let repair = """
                UPDATE steps SET step_payload=\(blob(response)) WHERE idx=101;
                UPDATE steps SET metadata=\(blob(changedUsage)) WHERE idx IN (100,101);
                """
            try check(sqlite3_exec(writer, repair, nil, nil, nil) == SQLITE_OK, "finish dialogue and usage sync in the WAL")
            let recovered = await partialMirrorIndex.scan(now: now, agents: [.antigravity])
            try check(recovered.sessions.first?.sourceFile == cliBody && recovered.sessions.first?.meteringFile == cliBody &&
                      recovered.profiles[.antigravity]?.events.map(\.tokens) == [156],
                      "a WAL commit alone can restore a complete mirrored dialogue and usage stream")
        }
        try database(agFile, "UPDATE steps SET metadata=\(blob(metadata))")
        try fm.removeItem(at: cliRoot)
        try database(agIndex, "ALTER TABLE conversation_summaries DROP COLUMN app_data_dir")
        func sidecarTurn(_ sender: String) -> Data {
            let envelope = string(2, two) + string(3, "system") + string(4, "follow up")
                + field(12, field(2, string(1, sender)))
            return field(114, field(4, envelope))
        }
        try database(agFile, """
            INSERT INTO steps VALUES (2,NULL,\(blob(sidecarTurn("another-sidecar"))));
            INSERT INTO steps VALUES (3,NULL,\(blob(sidecarTurn("concertino-project A"))));
            INSERT INTO steps VALUES (4,NULL,\(blob(response)));
            """)
        let delegated = try SessionLinkReader.read(linkedURI, home: home)
        try check(delegated.messages.map(\.text) == ["prompt text", "reply", "follow up", "reply"],
                  "only follow-ups from this project's Concertino sidecar appear in the transcript")
        let generation = field(1, field(4, string(11, "synthetic-response")) + string(19, "variant-id") + string(21, "Fixture (High)"))
        let unrelated = field(1, field(4, string(11, "other")) + string(19, "other-model") + string(21, "synthetic-response"))
        try database(agFile, """
            DELETE FROM steps WHERE idx >= 2;
            CREATE TABLE gen_metadata (idx INTEGER PRIMARY KEY, data BLOB);
            INSERT INTO gen_metadata VALUES (1,\(blob(generation))), (2,\(blob(unrelated))), (3,X'ff');
            """)
        let scanner = LocalIndex(home: home)
        let library = await scanner.scan(now: now)
        let settings = RecordedReplySettings(model: "gpt-6.3-astra", effort: "persistent")
        let direct = CodexSource.session(uuid: one, at: codex.deletingLastPathComponent())
        try check(library.sessions.first(where: { $0.uuid == one })?.recordedReply == settings &&
                  direct?.recordedReply == settings, "both index and direct navigation keep the thread’s recorded settings")
        let agSettings = try library.sessions.first(where: { $0.uuid == two }).map { try TranscriptSnapshot.load($0).replySettings }
        try check(agSettings == RecordedReplySettings(model: "variant-id", title: "Fixture", effort: "high"),
                  "show the matching Antigravity reply’s model and effort, not an unrelated newer generation")
        for agent in Agent.allCases {
            let subset = await scanner.scan(now: now, agents: [agent])
            try check(Set(subset.profiles.keys) == [agent] && !subset.sessions.isEmpty &&
                      subset.sessions.allSatisfy { $0.agent == agent } &&
                      subset.projects.allSatisfy { $0.agents == [agent] },
                      "disabling a source must also exclude its projects, quotas and transcripts")
        }
        let empty = await scanner.scan(now: now, agents: [])
        try check(empty.profiles.isEmpty && empty.sessions.isEmpty && empty.projects.isEmpty,
                  "a network-only installation must produce an empty library")
        let restoredSources = await scanner.scan(now: now)
        try check(restoredSources.sessions.map(\.id) == library.sessions.map(\.id),
                  "re-enabling a source restores the same conversations")
        try check(library.profiles[.antigravity]?.modelTokens == ["Fixture (High)": 155],
                  "use the exact generation request ID and count the same model's duplicated usage only once")
        let activityFirst = LocalIndex(home: home)
        _ = await activityFirst.tokenActivity(for: .antigravity, in: library)
        let rescanned = await activityFirst.scan(now: now)
        try check(rescanned.profiles[.antigravity]?.modelTokens == ["Fixture (High)": 155],
                  "an activity-only cache entry must not prevent reading the model on a later scan")
        for profile in library.profiles.values {
            try check(profile.recordedWeekTokens == profile.events.reduce(0) { $0 + $1.tokens },
                      "project, model, and session shares use all metered events as the denominator")
        }
        try checkSessionHooks(library, home: home, codex: one, antigravity: two)
        try check(library.projects.count == 1 && library.projects[0].agents.count == 2, "path, escaped URI and symlink must join")
        try check(library.projects[0].sessions.count == 2, "both agents' sessions should be visible")
        var filter = SessionFilter()
        try check(library.sessions.filter(filter.matches).map(\.uuid) == [one], "projects default to active main sessions")
        filter.status = .archived
        try check(library.sessions.filter(filter.matches).map(\.uuid) == [two], "read archived Antigravity conversations without duplicating chunks")
        filter.agent = .codex
        try check(library.sessions.filter(filter.matches).isEmpty, "combine agent and archive filters")
        filter.status = .all
        try check(library.sessions.filter(filter.matches).map(\.uuid) == [one], "all statuses still respect the agent filter")
        let child = Session(agent: .codex, uuid: UUID().uuidString, title: "Child", roots: [], created: now,
                            updated: now, archived: true, isChild: true, isSideChat: false, projectID: nil, sourceFile: rollout)
        try check(!filter.matches(child), "subagents are hidden by default")
        filter.includesSubagents = true
        try check(filter.matches(child), "subagents can be included alongside the other filters")
        filter.status = .active
        try check(!filter.matches(child), "an archived child does not leak into the active filter")
        let execRun = Session(agent: .codex, uuid: UUID().uuidString, title: "Headless exec", roots: [], created: now,
                              updated: now, archived: false, isChild: false, isSideChat: false, projectID: nil,
                              sourceFile: rollout, isHeadlessExec: true)
        try check(!SessionFilter().matches(execRun), "headless codex exec runs stay hidden from active lists")
        var allFilter = SessionFilter()
        allFilter.status = .all
        try check(allFilter.matches(execRun), "headless codex exec runs remain visible in All sessions")
        guard let cp = library.profiles[.codex], let ap = library.profiles[.antigravity] else { throw CheckFailed("two profiles") }
        try check(cp.tokens(since: now.addingTimeInterval(-18000), through: now) == 25, "duplicate counters and exact boundary")
        try check(cp.readings.reduce(0) { $0 + $1.tokens } == 195 && ap.readings.map(\.tokens) == [155] &&
                  Set(cp.readings.map(\.sessionID)) == ["codex/" + one],
                  "the 30-day attribution excludes future, repeated, and out-of-window requests")
        try check(cp.tokens(since: weekStart, through: now, includingStart: true) == 105 &&
                  cp.recordedWeekTokens == 105 && cp.apiEstimate.unpricedTokens == 195 && cp.hourlyTokens.reduce(0, +) == 105,
                  "pricing includes 30 local dates, weekly charts include seven, neither includes the prior second or future")
        try check(cp.quotas.count == 1 && cp.quotas[0].minutes == 10080 && cp.quotas[0].usedPercent == 19, "weekly primary is weekly")
        try check(ap.events.count == 1 && ap.events[0].tokens == 155, "model request duplication and token components")
        try check(ap.quotas.isEmpty && ap.available, "tokens do not imply quota")
        let codexDays = await scanner.tokenActivity(for: .codex, in: library)
        let agLink = "concertino://session/antigravity/" + two
        let firstPage = try SessionLinkReader.read(agLink, limit: 7, home: home)
        try check(firstPage.agent == "antigravity" && firstPage.messages.map(\.text) == ["prompt "] &&
                  firstPage.messages.first?.role == "user" && firstPage.nextOffset == 7, "read the addressed Antigravity transcript in pages")
        let nextPage = try SessionLinkReader.read(agLink, offset: 7, home: home)
        try check(nextPage.messages.map(\.text) == ["text", "reply"] && nextPage.messages.map(\.role) == ["user", "assistant"] &&
                  nextPage.messages.first?.characterOffset == 7 && nextPage.nextOffset == nil,
                  "preserve roles and continue the same message without internal step metadata")
        let codexLink = try SessionLinkReader.read("concertino://session/codex/" + one, home: home)
        try check(codexLink.messages.map(\.text) == ["question", "answer"] && codexLink.totalMessages == 2, "read the addressed Codex transcript")
        try check((try? SessionLinkReader.read("file:///private/tmp", home: home)) == nil &&
                  (try? SessionLinkReader.read(agLink, offset: 1000, home: home)) == nil &&
                  (try? SessionLinkReader.read("concertino://session/antigravity/" + one, home: home)) == nil,
                  "reject invalid links and offsets without substituting another agent's session")
        let antigravityDays = await scanner.tokenActivity(for: .antigravity, in: library)
        let earlyDay = Calendar.current.startOfDay(for: weekStart.addingTimeInterval(-1))
        try check(codexDays.tokens[earlyDay] == 50 && codexDays.tokens[priceStart] == 40 &&
                  codexDays.tokens.values.reduce(0, +) == 205,
                  "calendar includes usage before the seven-day cutoff, skips future events and repeated counters")
        try check(antigravityDays.tokens.values.reduce(0, +) == 155 && !antigravityDays.isLoading,
                  "deduplicate Antigravity requests when aggregating by day")
        for s in library.sessions {
            try check(Session.id(from: s.link) == s.id, "deep link round trip")
            let messages = try LocalIndex.messages(for: s)
            if s.agent == .codex {
                try check(messages.map(\.text) == ["question", "answer"] && s.originalLink?.absoluteString == "codex://threads/" + one, "Codex messages and native link")
            } else {
                try check(messages.map(\.text) == ["prompt text", "reply"] && messages.map(\.isUser) == [true, false], "Antigravity user-visible messages")
                try check(s.originalLink?.absoluteString == "antigravity://open?project=project%20A", "Antigravity project link encoding")
            }
        }
        let shifted = await scanner.scan(now: now.addingTimeInterval(8 * 86400))
        try check(shifted.profiles.values.allSatisfy { $0.events.isEmpty }, "refresh clears expired cached events")
        let archiveCache = home.appendingPathComponent("daily-cache")
        let historyIndex = LocalIndex(home: home, activityCacheDirectory: archiveCache)
        let archived = await historyIndex.tokenActivity(for: .codex, in: shifted)
        try check(archived.tokens.values.reduce(0, +) == 215, "read sessions last updated before the seven calendar days")
        try check((try? fm.contentsOfDirectory(atPath: archiveCache.path).count) == 1, "persist usage metadata for old logs")
        let reopened = LocalIndex(home: home, activityCacheDirectory: archiveCache)
        let cached = await reopened.tokenActivity(for: .codex, in: shifted)
        try check(cached.tokens == archived.tokens, "daily totals survive a new index and an on-disk cache read")
        let extra = meter(90, total: 232, last: 17)
        try (log.joined(separator: "\n") + "\n" + extra + "\n").write(to: rollout, atomically: true, encoding: .utf8)
        let updated = await reopened.tokenActivity(for: .codex, in: shifted)
        try check(updated.tokens.values.reduce(0, +) == 232, "changed rollouts invalidate both history caches")
        let undated = meter(100, total: 245, last: 13)
            .replacingOccurrences(of: iso.string(from: now.addingTimeInterval(100)), with: "unknown")
        let afterGap = log + [extra, undated, meter(110, total: 250, last: 5)]
        try afterGap.joined(separator: "\n").write(to: rollout, atomically: true, encoding: .utf8)
        let partial = await reopened.tokenActivity(for: .codex, in: shifted)
        try check(partial.tokens.values.reduce(0, +) == 237 && partial.isIncomplete,
                  "tokens without dates cannot inflate the next day or be reported as complete")
        let earlyRequest = sqlNow - 90 * 86400
        let earlyUsage = field(1, integer(1, earlyRequest)) + field(9, integer(2, 45) + string(11, "early-request"))
        try database(agFile, "INSERT INTO steps VALUES (2,\(blob(earlyUsage)),NULL);")
        let later = now.addingTimeInterval(420 * 86400)
        let oldLibrary = await historyIndex.scan(now: later)
        let earlyRequestDay = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: Double(earlyRequest)))
        for reader in [historyIndex, LocalIndex(home: home, activityCacheDirectory: archiveCache)] {
            let history = await reader.tokenActivity(for: .antigravity, in: oldLibrary)
            try check(history.tokens[earlyRequestDay] == 45 && history.tokens.values.reduce(0, +) == 200 &&
                      history.dates.contains(earlyRequestDay), "old Antigravity events extend history on fresh and cached reads")
        }
        let heldBody = home.appendingPathComponent("held.db")
        try fm.moveItem(at: agFile, to: heldBody)
        let missing = await scanner.scan(now: now)
        try check(missing.sessions.allSatisfy { $0.uuid != two } &&
                  missing.projects.flatMap(\.sessions).allSatisfy { $0.uuid != two } &&
                  missing.searchSessions(two).isEmpty && missing.profiles[.antigravity]?.sessions == 0,
                  "a remaining summary alone must not keep a deleted conversation in the library")
        let sharedPath = library.projects[0].path
        let onlyAntigravity: [String: Set<Agent>] = [sharedPath: [.antigravity]]
        try check(groupProjects([], registered: onlyAntigravity).isEmpty &&
                  groupProjects(missing.sessions, registered: onlyAntigravity).isEmpty,
                  "neither a stale registration nor another agent's unregistered chat should create an empty project")
        try check(missing.projects.first?.agents == [.codex, .antigravity] && missing.projects.first?.sessions.count == 1,
                  "a shared project with a chat on just one side must retain both agents for handoffs")
        try check(missing.profiles[.antigravity]?.issues == ["Missing local usage files for 1 recent sessions."],
                  "surface recent usage files that the index still references")
        let incomplete = await scanner.tokenActivity(for: .antigravity, in: missing)
        try check(incomplete.coverage(on: incomplete.today) == .incomplete && incomplete.tokens.isEmpty,
                  "show missing records as incomplete without adding estimated usage")
        try fm.moveItem(at: heldBody, to: agFile)
        let synced = await scanner.scan(now: now)
        try check(synced.searchSessions(two).count == 1 && synced.profiles[.antigravity]?.issues.isEmpty == true,
                  "a transcript arriving after the summary restores the chat and its usage on rescan")
        try check(groupProjects(synced.sessions, registered: onlyAntigravity).first?.sessions.map(\.uuid) == [two],
                  "a project must reappear when its only chat arrives, even if it is archived")
        try fm.removeItem(at: registration)
        let owner = UUID().uuidString.lowercased(), copyID = UUID().uuidString.lowercased()
        let copyFile = projectsDir.appendingPathComponent(copyID + ".json")
        let copy: [String: Any] = ["id": copyID, "sidecar": ["sidecarId": "concertino-" + owner],
                                   "projectResources": ["resources": [["gitFolder": ["folderUri": folder.absoluteString]]]]]
        let copyData = try JSONSerialization.data(withJSONObject: copy)
        try copyData.write(to: copyFile)
        let oneRegistered = await scanner.scan(now: now)
        try check(oneRegistered.projects.first?.agents == [.codex] && oneRegistered.projects.first?.sessions.count == 1,
                  "an automation copy cannot turn a Codex folder into a shared project after Antigravity removes it")
        try check(AntigravitySource.projectPaths(at: ag)[copyID] == nil,
                  "a leftover automation ID cannot be used for a handoff")
        try database(codex.deletingLastPathComponent().appendingPathComponent("state_5.sqlite"), "DELETE FROM projects;")
        let removed = await scanner.scan(now: now)
        try check(removed.projects.isEmpty && removed.sessions.count == 2 && removed.profiles[.codex]?.events.isEmpty == false, "removed projects stay hidden even while directory, orphan roots and historical sessions remain")
        let remainingCopy = try Data(contentsOf: copyFile)
        try check(remainingCopy == copyData, "scanning must leave Antigravity's automation records untouched")
        try fm.removeItem(at: copyFile)

        let otherLog = codex.appendingPathComponent("other.jsonl")
        try database(codex.deletingLastPathComponent().appendingPathComponent("state_5.sqlite"), """
            INSERT INTO threads (id,title,cwd,created_at,updated_at,rollout_path,source)
            VALUES ('\(UUID().uuidString)','Quota fixture','',\(sqlNow-800000),\(sqlNow-10),\(sqlString(otherLog.path)),'cli');
            """)
        try line(-3500, bothWindows).write(to: otherLog, atomically: true, encoding: .utf8)
        let weeklyOnly = await scanner.scan(now: now)
        try check(weeklyOnly.profiles[.codex]?.quotas.map(\.minutes) == [10080], "an older session cannot restore a removed five-hour window")
        try line(-10, bothWindows).write(to: otherLog, atomically: true, encoding: .utf8)
        let restored = await scanner.scan(now: now)
        try check(restored.profiles[.codex]?.quotas.first { $0.minutes == 300 }?.usedPercent == 0, "a newly reported five-hour window is visible at zero usage")
        let noWindows = #"{"type":"token_count","rate_limits":{"primary":null,"secondary":null}}"#
        try line(-1, noWindows).write(to: otherLog, atomically: true, encoding: .utf8)
        let cleared = await scanner.scan(now: now)
        try check(cleared.profiles[.codex]?.quotas.isEmpty == true, "an explicit empty report clears earlier windows across sessions")

        let resumedAt = now.addingTimeInterval(10 * 86400)
        let resumedLog = log + [meter(10 * 86400 - 1, total: 288, last: 73)]
        try resumedLog.joined(separator: "\n").write(to: rollout, atomically: true, encoding: .utf8)
        try fm.setAttributes([.modificationDate: resumedAt], ofItemAtPath: rollout.path)
        for reader in [scanner, LocalIndex(home: home)] {
            let resumed = await reader.scan(now: resumedAt)
            let daily = await reader.tokenActivity(for: .codex, in: resumed)
            try check(resumed.profiles[.codex]?.events.map(\.tokens) == [73] && daily.tokens[daily.today] == 73,
                      "a resumed rollout counts in both the profile and the calendar even with a ten-day-old index")
            try check(resumed.profiles[.codex]?.quotas.isEmpty == true,
                      "touching an old rollout must not revive its expired quota snapshot")
        }

        let chat = UUID().uuidString.lowercased()
        let orphan = UUID().uuidString.lowercased()
        try database(agIndex, """
            INSERT INTO conversation_summaries VALUES ('\(chat)','Chat',\(sqlString(uri)),'\(iso.string(from: now))','outside-of-project','');
            INSERT INTO conversation_summaries VALUES ('\(orphan)','Old project','[]','\(iso.string(from: now))','removed-project','');
            """)
        let standalone = AntigravitySource.index(at: ag)
        try check(standalone.sessions.filter(\.isProjectless).map(\.uuid) == [chat], "only the native Antigravity marker identifies a chat")
        try check(standalone.sessions.first { $0.uuid == chat }?.roots == [], "a chat's working directory must not create a project membership")
        try check(standalone.sessions.first { $0.uuid == chat }?.supportsGroupReply(in: home.path) == false,
                  "An Antigravity outside-of-project chat has no authorized desktop target")

        // The CLI and Desktop can use the exact same native project ID and working directory.
        try JSONSerialization.data(withJSONObject: agProject).write(to: registration)
        let mirroredCLI = UUID().uuidString.lowercased()
        let desktopUntitled = UUID().uuidString.lowercased()
        let cliOnlyID = UUID().uuidString.lowercased()
        try database(agIndex, """
            ALTER TABLE conversation_summaries ADD COLUMN source TEXT;
            INSERT INTO conversation_summaries VALUES ('\(mirroredCLI)','',\(sqlString(uri)),'2026-01-01','project A','','CORTEX_TRAJECTORY_SOURCE_CLI');
            INSERT INTO conversation_summaries VALUES ('\(desktopUntitled)','',\(sqlString(uri)),'2026-01-01','project A','','');
            """)
        try fm.createDirectory(at: cliFiles, withIntermediateDirectories: true)
        let cliIndex = cliRoot.appendingPathComponent("conversation_summaries.db")
        try database(cliIndex, """
            CREATE TABLE conversation_summaries (conversation_id TEXT,title TEXT,workspace_uris TEXT,last_modified_time TEXT,project_id TEXT);
            INSERT INTO conversation_summaries VALUES ('\(mirroredCLI)','',\(sqlString(uri)),'2026-01-02','project A');
            INSERT INTO conversation_summaries VALUES ('\(desktopUntitled)','',\(sqlString(uri)),'2026-01-02','project A');
            INSERT INTO conversation_summaries VALUES ('\(cliOnlyID)','CLI only',\(sqlString(uri)),'2026-01-02','project A');
            ALTER TABLE conversation_summaries ADD COLUMN app_data_dir TEXT;
            UPDATE conversation_summaries SET app_data_dir='antigravity-cli' WHERE conversation_id='\(cliOnlyID)';
            UPDATE conversation_summaries SET app_data_dir='antigravity' WHERE conversation_id='\(desktopUntitled)';
            """)
        try database(cliFiles.appendingPathComponent(mirroredCLI + ".db"), """
            CREATE TABLE steps (idx INTEGER PRIMARY KEY, metadata BLOB, step_payload BLOB);
            INSERT INTO steps VALUES (0,NULL,\(blob(user))),(1,NULL,\(blob(response)));
            """)
        let cliOnlyFile = cliFiles.appendingPathComponent(cliOnlyID + ".db")
        try fm.copyItem(at: cliFiles.appendingPathComponent(mirroredCLI + ".db"), to: cliOnlyFile)
        let desktopFile = agFiles.appendingPathComponent(desktopUntitled + ".db")
        try fm.copyItem(at: cliOnlyFile, to: desktopFile)
        let ghost = UUID().uuidString.lowercased()
        try database(cliIndex, """
            INSERT INTO conversation_summaries VALUES ('\(ghost)','Stale mirror',\(sqlString(uri)),'2026-01-02','project A','antigravity');
            """)
        let mixed = await scanner.scan(now: now)
        let projectSessions = mixed.projects.first { $0.path == canonicalRoot(folder.path) }?.sessions ?? []
        try check(!projectSessions.contains { $0.uuid == ghost } && mixed.searchSessions("Stale mirror").isEmpty &&
                  !mixed.recentSessions(for: .antigravity).contains { $0.uuid == ghost },
                  "a desktop conversation left only in the CLI summary index is not a readable chat")
        let arrivingMirror = cliFiles.appendingPathComponent(ghost + ".db")
        try fm.copyItem(at: cliOnlyFile, to: arrivingMirror)
        let recovered = await scanner.scan(now: now)
        try check(recovered.searchSessions(ghost).map(\.sourceFile) == [arrivingMirror] &&
                  recovered.searchSessions(ghost).first?.isAntigravityCLI == false,
                  "a restored mirror is usable even with no native body or native summary")
        let visible = Set(projectSessions.filter(SessionFilter().matches).map(\.uuid))
        try check(visible.contains(desktopUntitled) && visible.isDisjoint(with: [mirroredCLI, cliOnlyID]),
                  "project defaults show native Desktop conversations, even untitled or mirrored into a newer CLI index")
        let cliSessions = projectSessions.filter(SessionFilter(includesAntigravityCLI: true).matches).filter(\.isAntigravityCLI)
        try check(cliSessions.count == 2 && Set(cliSessions.map(\.uuid)) == [mirroredCLI, cliOnlyID] &&
                  cliSessions.allSatisfy { !$0.canLink && $0.clientName == "Antigravity CLI" },
                  "explicit CLI filter restores each CLI session once and keeps CLI sessions out of link candidates")
        guard let cliSession = mixed.searchSessions(mirroredCLI).first else { throw CheckFailed("CLI session in global search") }
        let cliPage = try SessionLinkReader.read(cliSession.link.absoluteString, home: home)
        try check(cliPage.messages.map(\.text) == ["prompt text", "reply"],
                  "a CLI session hidden from the default project view still opens its transcript")
    }

    static func subagentFamilies() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let codex = root.appendingPathComponent("codex")
        let logs = codex.appendingPathComponent("sessions")
        try fm.createDirectory(at: logs, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let parent = UUID().uuidString.lowercased()
        let child = UUID().uuidString.lowercased()
        let unrelated = UUID().uuidString.lowercased()
        let spawn = ["subagent": ["thread_spawn": ["parent_thread_id": parent, "agent_nickname": "Reviewer"]]]
        for id in [parent, child, unrelated] {
            var payload: [String: Any] = ["id": id, "cwd": root.path]
            if id == child { payload["source"] = spawn } else { payload["source"] = "cli" }
            if id == unrelated { payload["forked_from_id"] = parent }
            let data = try JSONSerialization.data(withJSONObject: ["type": "session_meta", "payload": payload])
            try data.write(to: logs.appendingPathComponent("rollout-" + id + ".jsonl"))
        }
        func checkCodex(_ nickname: String) throws {
            let sessions = CodexSource.index(at: codex).sessions
            let agent = sessions.first { $0.uuid == child }
            try check(sessions.count == 3 && sessions.filter(\.isChild).count == 1 &&
                      agent?.agentNickname == nickname && agent?.parentSessionID == "codex/" + parent &&
                      sessions.first { $0.uuid == unrelated }?.parentSessionID == nil,
                      "Match the native spawn, never a fork or similar title")
            try check(CodexSource.session(uuid: child, at: codex)?.parentSessionID == agent?.parentSessionID,
                      "Single-thread and full scans must agree on the parent")
        }
        try checkCodex("Reviewer")
        let state = codex.appendingPathComponent("state_5.sqlite")
        try database(state, """
            CREATE TABLE threads (id TEXT, title TEXT, cwd TEXT, created_at INTEGER, updated_at INTEGER,
                rollout_path TEXT, source TEXT, agent_nickname TEXT, attached_thread_parent_id TEXT);
            CREATE TABLE thread_spawn_edges (child_thread_id TEXT, parent_thread_id TEXT);
            INSERT INTO thread_spawn_edges VALUES ('\(child)','\(parent)');
            """)
        for id in [parent, child, unrelated] {
            try database(state, """
                INSERT INTO threads VALUES ('\(id)', 'Same title', \(sqlString(root.path)), 0, 0,
                    'sessions/rollout-\(id).jsonl', 'desktop', 'Reader', '');
                """)
        }
        try checkCodex("Reader")
        let source = String(decoding: try JSONEncoder().encode(spawn), as: UTF8.self)
        try database(state, """
            UPDATE threads SET source = \(sqlString(source)) WHERE id = '\(child)';
            UPDATE thread_spawn_edges SET parent_thread_id = '\(unrelated)';
            """)
        try check(CodexSource.session(uuid: child, at: codex)?.parentSessionID == nil, "Reject conflicting spawn records")
        try database(state, """
            INSERT INTO thread_spawn_edges VALUES ('\(child)','\(parent)');
            UPDATE threads SET source = 'desktop' WHERE id = '\(child)';
            """)
        try check(CodexSource.session(uuid: child, at: codex)?.parentSessionID == nil, "Reject ambiguous native parents")
        try database(state, """
            DELETE FROM thread_spawn_edges WHERE parent_thread_id = '\(unrelated)';
            UPDATE threads SET attached_thread_parent_id = '\(parent)' WHERE id = '\(child)';
            """)
        try check(CodexSource.session(uuid: child, at: codex)?.parentSessionID == nil, "A side conversation is not an agent")

        let ag = root.appendingPathComponent("antigravity")
        let cli = root.appendingPathComponent("antigravity-cli")
        func mirror(_ location: URL, owner: String) throws {
            try fm.createDirectory(at: location, withIntermediateDirectories: true)
            try database(location.appendingPathComponent("conversation_summaries.db"), """
                CREATE TABLE conversation_summaries (conversation_id TEXT, title TEXT, workspace_uris TEXT,
                    last_modified_time INTEGER, project_id TEXT, parent_conversation_id TEXT);
                INSERT INTO conversation_summaries VALUES ('\(parent)','Main','[]',1,'p',''),
                    ('\(child)','Worker','[]',2,'p','\(owner)'),
                    ('\(unrelated)','Other','[]',2,'p','\(unrelated)');
                """)
        }
        try mirror(ag, owner: parent)
        let first = AntigravitySource.index(at: ag).sessions
        try check(first.first { $0.uuid == child }?.parentSessionID == "antigravity/" + parent &&
                  first.first { $0.uuid == unrelated }?.parentSessionID == nil, "Keep Antigravity IDs in their own namespace")
        let db = ag.appendingPathComponent("conversation_summaries.db")
        let task = field(8, string(1, "image-generator") + string(2, "Map legend"))
        let descriptor = field(17, field(4, string(1, "image-generator")) + string(5, parent) + task)
        let mismatched = field(17, string(5, unrelated) + task)
        let second = UUID().uuidString.lowercased()
        try database(db, """
            ALTER TABLE conversation_summaries ADD COLUMN agent_name TEXT;
            ALTER TABLE conversation_summaries ADD COLUMN raw_summary BLOB;
            UPDATE conversation_summaries SET agent_name='image-generator', raw_summary=\(blob(descriptor))
                WHERE conversation_id IN ('\(child)', '\(parent)');
            INSERT INTO conversation_summaries VALUES ('\(second)', '', '[]', 2, 'p', '\(parent)', 'browser', \(blob(mismatched)));
            """)
        let titled = AntigravitySource.index(at: ag).sessions
        try check(titled.first { $0.uuid == child }?.title == "Worker" &&
                  titled.first { $0.uuid == parent }?.agentNickname == nil &&
                  titled.first { $0.uuid == second }?.title == Session.untitledTitle,
                  "Keep explicit titles and ignore child metadata unrelated to the indexed parent")
        try database(db, "UPDATE conversation_summaries SET title='  ' WHERE conversation_id='\(child)'")
        guard let worker = AntigravitySource.index(at: ag, conversation: UUID(uuidString: child)).sessions.first else {
            throw CheckFailed("Missing Antigravity subagent")
        }
        try check(worker.title == "Map legend" && worker.agentNickname == "image-generator" && worker.replyDirectory() == nil,
                  "Recover the distinct task title and role without reading or enabling the child conversation")
        func assignment(_ sender: String, to: String, from: String, text: String) -> Data {
            let source = field(12, field(1, string(1, "origin")) + string(4, from))
            let addressed = string(2, to) + string(3, sender) + string(4, text) + source
            return field(114, string(1, "Hidden agent context") + field(4, addressed))
        }
        try fm.createDirectory(at: worker.sourceFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try database(worker.sourceFile, """
            CREATE TABLE steps (idx INTEGER PRIMARY KEY, step_payload BLOB);
            INSERT INTO steps VALUES
                (0, \(blob(assignment(parent, to: unrelated, from: parent, text: "Wrong target")))),
                (1, \(blob(assignment(unrelated, to: child, from: parent, text: "Wrong sender")))),
                (2, \(blob(assignment(parent, to: child, from: unrelated, text: "Unrelated event")))),
                (3, \(blob(assignment(parent, to: child, from: parent, text: "Draw the map legend")))),
                (4, \(blob(field(20, string(8, "Done")))));
            """)
        let transcript = try TranscriptSnapshot.load(worker)
        let external = try AntigravitySource.transcript(in: worker)
        try check(transcript.messages.map(\.text) == ["Draw the map legend", "Done"] &&
                  transcript.messages.map(\.isDelegatedTask) == [true, false] && external.sidecarInputs.isEmpty &&
                  external.messages.map(\.text) == ["Done"],
                  "Display only parent assignments addressed to this child, separate from sidecar replies")
        var detached = worker
        detached.parentSessionID = nil
        let refreshed = try TranscriptSnapshot.load(detached, cached: transcript)
        try check(refreshed.messages.map(\.text) == ["Done"], "Changing parent metadata invalidates cached assignments")
        try mirror(cli, owner: unrelated)
        let merged = AntigravitySource.index(at: ag).sessions.first { $0.uuid == child }
        try check(merged?.isChild == true && merged?.parentSessionID == nil, "Do not guess when two clients disagree")
        try database(cli.appendingPathComponent("conversation_summaries.db"), """
            UPDATE conversation_summaries SET title='Untitled session', last_modified_time=9,
                parent_conversation_id='\(parent)' WHERE conversation_id='\(child)';
            """)
        let fresh = AntigravitySource.index(at: ag).sessions.first { $0.uuid == child }
        try check(fresh?.title == "Map legend" && fresh?.agentNickname == "image-generator" &&
                  fresh?.parentSessionID == worker.parentSessionID, "Keep native task metadata across a newer untitled mirror")
    }

    static func codexSessionVisibility() throws {
        let request = "You are the user-facing Designer in Concertino. Respond in the user's language.\nPlan only."
        let task = "You are the Worker in Concertino. Only make the changes explicitly requested in this project."
        let ownTitle = "You are the Worker in Concertino. My own session"
        try check(Session.clientTitle(request + "\n\nUser request\n整理资料。继续核对。") == "整理资料" &&
                  Session.clientTitle(task + "\n\nTask\nCheck notes\n\nPrevious results\nPrivate context") == "Check notes" &&
                  Session.clientTitle(String(request.prefix(80))) == "Concertino" &&
                  Session.clientTitle(ownTitle) == ownTitle, "Only clean old generated titles and omit prior results")

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let logs = root.appendingPathComponent("sessions")
        try fm.createDirectory(at: logs, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let parent = UUID().uuidString.lowercased()
        let side = UUID().uuidString.lowercased()
        let fork = UUID().uuidString.lowercased()
        func writeLog(_ id: String, metadata: [String: Any]) throws -> URL {
            let file = logs.appendingPathComponent("rollout-" + id + ".jsonl")
            let header: [String: Any] = ["type": "session_meta", "payload": metadata]
            try JSONSerialization.data(withJSONObject: header, options: [.sortedKeys]).write(to: file)
            return file
        }
        let sideLog = try writeLog(side, metadata: ["id": side, "attached_thread": true, "forked_from_id": parent])
        let forkLog = try writeLog(fork + "_" + UUID().uuidString, metadata: ["id": fork, "forked_from_id": parent])
        // A second rollout for the same thread must not create another conversation.
        _ = try writeLog(fork + "_" + UUID().uuidString, metadata: ["id": fork])
        let titleEntry = ["id": fork, "thread_name": "Independent fork"]
        try JSONEncoder().encode(titleEntry).write(to: root.appendingPathComponent("session_index.jsonl"))
        func checkFilters() throws {
            let index = CodexSource.index(at: root)
            try check(index.issues.isEmpty, "read the side chat fixture")
            var filter = SessionFilter()
            let active = index.sessions.filter(filter.matches)
            try check(active.map(\.uuid) == [fork] && active.first?.title == "Independent fork",
                      "only one named row for the independent fork is active")
            filter.includesSubagents = true
            try check(index.sessions.filter(filter.matches).map(\.uuid) == [fork], "showing subagents does not expose side chats in Active")
            filter.status = .all
            filter.includesSubagents = false
            try check(Set(index.sessions.filter(filter.matches).map(\.uuid)) == [side, fork], "side chats remain indexed as user conversations")
            filter.status = .archived
            try check(index.sessions.filter(filter.matches).isEmpty, "hiding a side chat does not archive it")
        }
        try JSONEncoder().encode(["projectless-thread-ids": [side, fork.uppercased()]]).write(to: root.appendingPathComponent(".codex-global-state.json"))
        try checkFilters() // Rollout-only installation.
        try check(Set(CodexSource.index(at: root).sessions.filter(\.isProjectless).map(\.uuid)) == [side, fork], "match explicitly marked rollout-only chats by UUID")
        let state = root.appendingPathComponent("state_5.sqlite")
        try database(state, """
            CREATE TABLE threads (id TEXT,title TEXT,cwd TEXT,created_at INTEGER,updated_at INTEGER,rollout_path TEXT,source TEXT);
            INSERT INTO threads VALUES ('\(side)','Side','',0,0,\(sqlString(sideLog.path)),'vscode');
            """)
        try checkFilters() // Older SQLite schema uses the rollout marker.
        try check(CodexSource.index(at: root).sessions.filter(\.isProjectless).map(\.uuid) == [side], "a leftover log and old projectless ID cannot restore a chat removed from the desktop index")
        try database(state, """
            ALTER TABLE threads ADD COLUMN attached_thread_parent_id TEXT;
            UPDATE threads SET attached_thread_parent_id = '\(parent)' WHERE id = '\(side)';
            INSERT INTO threads VALUES ('\(fork)','Independent fork','',0,0,\(sqlString(forkLog.path)),'vscode',NULL);
            """)
        try fm.removeItem(at: sideLog)
        try checkFilters() // Current SQLite index is sufficient even if the log is missing.
        let other = UUID().uuidString.lowercased()
        try database(state, """
            INSERT INTO threads VALUES ('\(other)','Independent fork','',0,0,'','vscode',NULL);
            """)
        let active = CodexSource.index(at: root).sessions.filter(SessionFilter().matches)
        try check(active.map(\.uuid).sorted() == [fork, other].sorted(),
                  "distinct threads with the same title and timestamp remain visible")
        try database(state, """
            ALTER TABLE threads ADD COLUMN project_id TEXT;
            UPDATE threads SET cwd=\(sqlString(root.path));
            UPDATE threads SET project_id='new-project' WHERE id='\(side)';
            """)
        let classified = CodexSource.index(at: root).sessions
        try check(classified.filter(\.isProjectless).map(\.uuid) == [fork], "honor current project assignment over a stale chat marker")
        let projects = groupProjects(classified, registered: [root.path: [.codex]])
        try check(!projects.flatMap(\.sessions).contains(where: \.isProjectless), "a projectless chat cannot also appear under its working directory")

        let workspace = root.appendingPathComponent("Custom Chat Workspace").path
        let day = workspace + "/2026-11-27"
        try database(state, """
            CREATE TABLE projects (id TEXT);
            CREATE TABLE project_roots (project_id TEXT, path TEXT, position INTEGER);
            ALTER TABLE threads ADD COLUMN thread_source TEXT;
            ALTER TABLE threads ADD COLUMN archived INTEGER DEFAULT 0;
            INSERT INTO projects VALUES ('registered');
            INSERT INTO project_roots VALUES ('registered',\(sqlString(day + "/project")),0);
            """)
        func addDesktopChat(_ slug: String, kind: String = "user", parentID: String? = nil,
                            archived: Bool = false, runtimeRoot: String? = nil, projectID: String? = nil) throws -> String {
            let id = UUID().uuidString.lowercased(), cwd = day + "/" + slug
            let log = try writeLog(id, metadata: ["id": id, "cwd": cwd, "runtime_workspace_roots": [runtimeRoot ?? workspace],
                                                  "thread_source": kind])
            try database(state, """
                INSERT INTO threads (id,title,cwd,created_at,updated_at,rollout_path,source,thread_source,attached_thread_parent_id,archived,project_id)
                VALUES ('\(id)','Voice Chat Fork',\(sqlString(cwd)),0,0,\(sqlString(log.path)),'vscode','\(kind)',
                        \(parentID.map(sqlString) ?? "NULL"),\(archived ? 1 : 0),\(projectID.map(sqlString) ?? "NULL"));
                """)
            return id
        }
        let main = try addDesktopChat("conversation")
        let attached = try addDesktopChat("conversation", parentID: main)
        let closed = try addDesktopChat("older", archived: true)
        let voice = try addDesktopChat("voice", kind: "voice_chat")
        _ = try addDesktopChat("project/nested")
        _ = try addDesktopChat("project")
        _ = try addDesktopChat("former-project", runtimeRoot: day + "/former-project")
        _ = try addDesktopChat("moved", projectID: "registered")
        try JSONEncoder().encode(["projectless-thread-ids": [voice, fork]]).write(to: root.appendingPathComponent(".codex-global-state.json"))
        let chats = CodexSource.index(at: root).sessions.filter(\.isProjectless)
        try check(Set(chats.map(\.uuid)) == [main, attached, closed], "use Codex workspace metadata even with a stale desktop list")
        try check(chats.filter(SessionFilter().matches).map(\.uuid) == [main], "only the independent main chat is active, regardless of its title")
        let child = UUID().uuidString.lowercased()
        _ = try writeLog(child, metadata: ["id": child, "cwd": root.path, "thread_source": "subagent", "source": "vscode"])
        try check(CodexSource.index(at: root).sessions.first { $0.uuid == child }?.isChild == true,
                  "a subagent identified only by rollout thread_source is still a child")

        guard let standalone = chats.first(where: { $0.uuid == main }), let cwd = standalone.replyDirectory() else {
            throw CheckFailed("Missing the native standalone process directory")
        }
        try check(chats.filter { $0.supportsGroupReply(in: cwd) }.map(\.uuid) == [main] &&
                  !standalone.supportsGroupReply(in: day) && !standalone.supportsOriginalDesktop(in: cwd) &&
                  !standalone.canLink && !standalone.allowsStoredLink,
                  "Only the original independent desktop thread can reply, without becoming a project")
        let turn = try ConversationTurn(original: standalone, directory: cwd, prompt: "Question", requestID: UUID())
        func recheck() throws -> Session {
            try CodexSource.standaloneSession(main, at: root, directory: cwd, file: standalone.sourceFile)
        }
        try check((try? recheck()) == nil, "Do not invent a directory for a detached thread")
        try fm.createDirectory(atPath: cwd, withIntermediateDirectories: true)
        let fresh = try recheck()
        try check(fresh.isProjectless && fresh.roots.isEmpty && turn.matchesOriginalSource(fresh),
                  "Single-thread lookup must preserve the original standalone identity")
        let progress: [String: Any] = ["thread": main, "turn": "group", "answer": "ok",
                                       "creating": false, "submitting": true]
        try JSONSerialization.data(withJSONObject: progress).write(to: root.appendingPathComponent("progress.json"))
        var body = try Data(contentsOf: standalone.sourceFile)
        body.append(Data("""

        {"type":"turn_context","payload":{"turn_id":"group"}}
        {"type":"event_msg","payload":{"type":"agent_message","message":"ok"}}
        {"type":"turn_context","payload":{"turn_id":"later"}}
        {"type":"event_msg","payload":{"type":"agent_message","message":"different"}}

        """.utf8))
        try body.write(to: standalone.sourceFile)
        guard let receipt = try CodexWorkflow.syncedOriginalReceipt(turn, in: root, session: recheck()) else {
            throw CheckFailed("Missing the independent thread receipt")
        }
        let answer = try turn.originalReply(receipt, in: recheck())
        try check(receipt.projectID == nil && answer == "ok", "Resolve the exact reply in a thread with no project")
        for mutation in ["archived=1", "cwd=''", "cwd=" + sqlString(day + "/other"), "source='cli'", "source='exec'",
                         "thread_source='subagent'", "attached_thread_parent_id='parent'", "project_id='registered'",
                         "rollout_path=" + sqlString(forkLog.path)] {
            try database(state, "UPDATE threads SET \(mutation) WHERE id='\(main)'")
            let current = CodexSource.session(uuid: main, at: root)
            try check((try? recheck()) == nil && current.map(turn.matchesOriginalSource) != true,
                      "Revalidate the original standalone member after a change to " + mutation)
            try database(state, """
                UPDATE threads SET archived=0, cwd=\(sqlString(cwd)), source='vscode', thread_source='user',
                    attached_thread_parent_id=NULL, project_id=NULL, rollout_path=\(sqlString(standalone.sourceFile.path))
                    WHERE id='\(main)'
                """)
        }
        try database(state, "INSERT INTO project_roots VALUES ('registered',\(sqlString(cwd)),1)")
        let reclassified = CodexSource.session(uuid: main, at: root)
        try check(reclassified?.supportsOriginalDesktop(in: cwd) == true &&
                  reclassified.map(turn.matchesOriginalSource) == false && (try? recheck()) == nil,
                  "The same thread and cwd cannot silently change from standalone to a project")
        try database(state, "DELETE FROM project_roots WHERE position=1")
        _ = try writeLog(main, metadata: ["id": main, "cwd": day + "/elsewhere", "runtime_workspace_roots": [workspace]])
        try check((try? recheck()) == nil, "Reject a conflicting native working directory")
        _ = try writeLog(main, metadata: ["id": parent, "cwd": cwd, "runtime_workspace_roots": [workspace]])
        try check((try? recheck()) == nil, "A conflicting rollout ID must stop before invoking the original desktop")
    }

    static func projectMembershipAndRecents() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let root = home.appendingPathComponent(".codex")
        let a = home.appendingPathComponent("A"), b = a.appendingPathComponent("B")
        for dir in [root, b] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let nested = b.appendingPathComponent("src").path
        let state = root.appendingPathComponent("state_5.sqlite")
        try database(state, """
            CREATE TABLE threads (id TEXT, title TEXT, cwd TEXT, created_at INTEGER, updated_at INTEGER, rollout_path TEXT, source TEXT, project_id TEXT, attached_thread_parent_id TEXT);
            CREATE TABLE projects (id TEXT);
            CREATE TABLE project_roots (project_id TEXT, path TEXT, position INTEGER);
            INSERT INTO projects VALUES ('a'),('b');
            INSERT INTO project_roots VALUES ('a',\(sqlString(a.path)),0),('b',\(sqlString(b.path)),0);
            """)
        func add(_ title: String, cwd: String, project: String) throws -> String {
            let id = UUID().uuidString.lowercased()
            try database(state, """
                INSERT INTO threads VALUES ('\(id)',\(sqlString(title)),\(sqlString(cwd)),1,1,'','cli',\(sqlString(project)),NULL);
                """)
            return id
        }
        _ = try add("nested", cwd: nested, project: "a")
        _ = try add("moved", cwd: a.path, project: "b")
        _ = try add("inferred", cwd: nested, project: "")
        _ = try add("removed", cwd: a.path, project: "deleted")
        _ = try add("similar prefix", cwd: a.path + "-other", project: "")
        let old = try add("legacy assignment", cwd: a.path, project: "")
        let stale = try add("retired migration", cwd: a.path, project: "")
        let deleted = try add("deleted legacy project", cwd: a.path, project: "")
        let split = try add("split project", cwd: nested, project: "")
        let ambiguous = try add("ambiguous", cwd: home.path, project: "")
        let desktop: [String: Any] = [
            "thread-project-assignments": [old: ["projectId": "old-b"], stale: ["projectId": "earlier-b"],
                                           deleted: ["projectId": "gone"], split: ["projectId": "split"], ambiguous: ["projectId": "split"]],
            "local-projects": ["earlier-b": ["rootPaths": [b.path]], "gone": ["rootPaths": [home.appendingPathComponent("gone").path]],
                               "split": ["rootPaths": [a.path, b.path]]],
            "app-server-project-id-by-legacy-project-id-by-host": ["local:" + root.path: ["old-b": "b", "earlier-b": "retired"]]
        ]
        try JSONSerialization.data(withJSONObject: desktop).write(to: root.appendingPathComponent(".codex-global-state.json"))
        let index = CodexSource.index(at: root)
        let projects = groupProjects(index.sessions, registered: index.registered.reduce(into: [:]) { $0[$1] = [.codex] })
        try check(Set(projects.first { $0.name == "A" }?.sessions.map(\.title) ?? []) == ["nested"], "an explicit project wins over a nested project")
        try check(Set(projects.first { $0.name == "B" }?.sessions.map(\.title) ?? []) == ["moved", "inferred", "legacy assignment", "retired migration", "split project"],
                  "use reassignment, current legacy mapping and deepest directory boundary")
        try check(index.sessions.filter { [deleted, ambiguous].contains($0.uuid) }.allSatisfy { $0.roots.isEmpty && !$0.isProjectless },
                  "a lost or ambiguous assignment cannot attach a session to an unrelated project or Chats")
        var library = Library()
        library.projects = projects
        var chat = index.sessions.first { $0.title == "similar prefix" }!
        chat.isProjectless = true
        let projectSession = index.sessions.first { $0.title == "moved" }!
        let orphan = index.sessions.first { $0.title == "removed" }!
        library.sessions = [orphan, chat, projectSession]
        try check(library.recentSessions(for: .codex) == [chat, projectSession] && library.recentSessions(for: .antigravity).isEmpty,
                  "recent sessions preserve activity order across chats and projects and skip orphaned sessions")
        let archived = Session(agent: .antigravity, uuid: UUID().uuidString, title: chat.title, roots: [], created: nil,
                               updated: .distantPast, archived: true, isChild: false, isSideChat: false,
                               projectID: nil, sourceFile: root, isProjectless: true)
        library.sessions.append(archived)
        try check(library.searchSessions(chat.title.uppercased()) == [chat, archived], "global search includes active and archived chats across agents")
        try check(library.searchSessions(projectSession.uuid) == [projectSession] && library.searchSessions(orphan.uuid).isEmpty &&
                  library.searchSessions("").isEmpty, "global ID search is limited to current library membership")
        let matches = (1...30).map { index in
            Session(agent: .codex, uuid: UUID().uuidString, title: "Shared search term \(index)", roots: [], created: nil,
                    updated: .distantPast, archived: false, isChild: false, isSideChat: false,
                    projectID: nil, sourceFile: root, isProjectless: true)
        }
        library.sessions += matches
        try check(library.searchSessions("shared search term") == matches, "global search exposes every match in library order")
    }

    static func desktopObservation() throws {
        // Synthetic uptime starts after the first 12 seconds of in-worker observation.
        func schedule(_ agent: Agent, target: String?) -> AntigravityWorkflow.DesktopObservation {
            let source = Session(agent: agent, uuid: "original", title: "", roots: [], created: nil, updated: .distantPast,
                                 archived: false, isChild: false, isSideChat: false, projectID: nil,
                                 sourceFile: URL(fileURLWithPath: "/unused"))
            return .init(source: source, target: target, now: 12)
        }
        var direct = schedule(.antigravity, target: "original")
        var now: TimeInterval = 12
        let checks = (0..<65).map { _ in
            now += direct.interval
            direct.advance(at: now, changed: false)
            return now
        }
        try check(checks.first { $0 >= 19.1 } == 20 && checks.first { $0 >= 37.1 } == 38,
                  "A recent original reply should be noticed on the next one-second check")
        try check(checks.suffix(6) == [72, 74, 78, 86, 96, 106] && direct.deadline == 3612,
                  "An unchanged conversation backs off without extending the one-hour deadline")
        direct.advance(at: 116, changed: true)
        try check(direct.interval == 1 && direct.deadline == 3716, "New transcript progress restores fast observation")
        for var other in [schedule(.codex, target: "original"), schedule(.antigravity, target: nil),
                          schedule(.antigravity, target: "different")] {
            var time: TimeInterval = 12
            for expected in [14, 18, 26, 36, 46] {
                time += other.interval
                try check(time == TimeInterval(expected), "New and linked chats retain the original backoff")
                other.advance(at: time, changed: true)
            }
            try check(other.deadline == 3646, "File changes still extend observation for linked chats")
        }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("steps.db")
        try database(file, "CREATE TABLE steps (idx INTEGER PRIMARY KEY); INSERT INTO steps VALUES (7)")
        func expectReply(_ regular: Bool, _ early: Bool, _ reason: String) throws {
            let normal = try AntigravityWorkflow.DesktopObservation.groupReplyReady(in: file, step: 7, early: false)
            let accelerated = try AntigravityWorkflow.DesktopObservation.groupReplyReady(in: file, step: 7, early: true)
            try check(normal == regular && accelerated == early, reason)
        }
        try expectReply(true, false, "Legacy desktop steps keep the original cadence")
        try database(file, "ALTER TABLE steps ADD COLUMN step_type INTEGER; ALTER TABLE steps ADD COLUMN status INTEGER")
        try expectReply(true, false, "Older rows without step metadata never fast-track a reply")
        try database(file, "UPDATE steps SET step_type=15,status=1")
        try expectReply(false, false, "An idle summary cannot make a streaming reply final")
        try database(file, "UPDATE steps SET status=3")
        try expectReply(true, true, "The completed planner can be collected at the earlier check")
        try database(file, "INSERT INTO steps VALUES(8, 17, 3)")
        try expectReply(true, true, "Trailing checkpoints leave the completed reply intact")
        try database(file, "INSERT INTO steps VALUES(9, 21, 1)")
        try expectReply(false, false, "An intermediate planner with a tool in flight is not an answer")
        try database(file, "INSERT INTO steps VALUES(10, 15, 3)")
        try expectReply(false, false, "Another completed step cannot verify the earlier planner")
        let canWake = try AntigravityWorkflow.DesktopObservation.groupReplyReady(in: file, step: nil, early: true)
        try check(canWake, "Wake only to recheck the corresponding post and its own reply")
        try database(file, "DELETE FROM steps WHERE idx>8; INSERT INTO steps VALUES(9, 101, 3)")
        try expectReply(true, false, "A different user's post cannot wake or suppress the earlier answer")
        let other = try AntigravityWorkflow.DesktopObservation.groupReplyReady(in: file, step: nil, early: true)
        try check(!other, "A new input is not a completed planner")
    }

    static func linkCandidates() throws {
        func session(_ agent: Agent, roots: [String] = ["/project"], archived: Bool = false,
                     child: Bool = false, side: Bool = false) -> Session {
            Session(agent: agent, uuid: UUID().uuidString, title: "Same title", roots: roots, created: nil, updated: .distantPast,
                    archived: archived, isChild: child, isSideChat: side, projectID: nil, sourceFile: URL(fileURLWithPath: "/unused"))
        }
        let codex = session(.codex), antigravity = session(.antigravity, roots: ["/another", "/project"])
        let otherProject = session(.codex, roots: ["/unrelated"])
        let ineligible = [session(.codex, archived: true), session(.antigravity, archived: true),
                          session(.codex, child: true), session(.antigravity, child: true),
                          session(.codex, side: true), session(.antigravity, roots: [])]
        var library = Library()
        library.sessions = [codex, antigravity, otherProject] + ineligible
        try check(library.linkCandidates(for: codex.id) == [antigravity] && library.linkCandidates(for: antigravity.id) == [codex],
                  "both agents can link only an active main session from the other agent sharing a project")
        try check(ineligible.allSatisfy { library.linkCandidates(for: $0.id).isEmpty }, "ineligible sessions cannot start links")
        library.sessions.removeAll { $0.id == antigravity.id }
        try check(library.linkCandidates(for: antigravity.id).isEmpty && library.linkCandidates(for: codex.id).isEmpty,
                  "a session removed during refresh cannot be either endpoint")
    }

    static func checkSessionHooks(_ library: Library, home: URL, codex: String, antigravity: String) throws {
        let suite = "io.github.idealstarry.concertino.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = home.appendingPathComponent("delivered")
        func notice(_ agent: Agent, _ id: String) throws -> String? {
            let event: [String: String] = agent == .codex ? ["session_id": id, "hook_event_name": "UserPromptSubmit"] : ["conversationId": id]
            let result = try SessionLinkHook.response(agent: agent, input: JSONEncoder().encode(event),
                                                     preferences: defaults, deliveryDirectory: directory)
            if agent == .codex { return (result["hookSpecificOutput"] as? [String: String])?["additionalContext"] }
            return (result["injectSteps"] as? [[String: [String: String]]])?.first?["systemMessage"]?["systemMessage"]
        }
        let pair = SessionPair("codex/" + codex, "antigravity/" + antigravity)
        let before = try notice(.codex, codex)
        try check(before == nil && !FileManager.default.fileExists(atPath: directory.path), "unlinked conversations are silent")
        SessionLinks.save([pair], in: defaults)
        try SessionLinks.set(true, pair: pair, sessions: library.sessions, in: defaults, directory: directory)
        let other = SessionPair("codex/" + UUID().uuidString.lowercased(), pair.first)
        try SessionLinks.set(true, pair: other, sessions: [], in: UserDefaults(suiteName: suite)!, directory: directory)
        let afterRemoval = try SessionLinks.set(false, pair: other, sessions: [], in: defaults, directory: directory)
        try check(afterRemoval == [pair], "removing a pair preserves another writer's link")
        let callerDir = home.appendingPathComponent("caller-contexts")
        let nested = try SessionLinkHook.response(agent: .codex, input: JSONEncoder().encode([
            "session_id": codex, "hook_event_name": "UserPromptSubmit", "agent_id": "nested"
        ]), preferences: defaults, deliveryDirectory: directory, callerDirectory: callerDir)
        try check(nested.isEmpty, "A nested agent cannot receive the parent chat’s caller context")
        let hookInput = try JSONEncoder().encode(["session_id": codex, "hook_event_name": "UserPromptSubmit"])
        let bound = try SessionLinkHook.response(agent: .codex, input: hookInput, preferences: defaults,
                                                  deliveryDirectory: directory, callerDirectory: callerDir)
        let key = try AntigravityWorkflow.hookContext(uuid: codex, in: callerDir)
        try check((bound["hookSpecificOutput"] as? [String: String])?["additionalContext"]?.contains(key) == true,
                  "the Codex hook supplies a stable caller context independent of titles or recent activity")
        let codexContext = (bound["hookSpecificOutput"] as? [String: String])?["additionalContext"]
        try check(codexContext?.contains("create_antigravity_session") == true &&
                  codexContext?.contains("Only if the current user explicitly") == true &&
                  codexContext?.contains("independent review or multi-agent testing") == true &&
                  codexContext?.contains("independent_review=true if offered") == true,
                  "reviews must be opt-in on the calling turn and support older tool schemas")
        let first = try notice(.codex, codex), second = try notice(.antigravity, antigravity)
        try check(first?.contains("concertino://session/antigravity/" + antigravity) == true && first?.contains("Antigravity sample") == true,
                  "Codex receives the linked conversation without a pasted URI")
        try check(second?.contains("concertino://session/codex/" + codex) == true && second?.contains("Codex sample") == true &&
                  second?.contains("question") == false, "Antigravity receives reference metadata without transcript text")
        let duplicate = try notice(.antigravity, antigravity)
        let unrelated = try notice(.codex, antigravity)
        try check(duplicate == nil && unrelated == nil, "tool loops and unlinked siblings receive no extra context")
        SessionLinks.save([], in: defaults)
        let removed = try notice(.antigravity, antigravity), removedCodex = try notice(.codex, codex)
        let alreadyRemoved = try notice(.antigravity, antigravity)
        try check(removed?.contains("no linked sessions") == true && removedCodex?.contains("no linked sessions") == true &&
                  alreadyRemoved == nil, "unlinking supersedes earlier notices in both conversations")
        SessionLinks.save([pair], in: defaults)
        let relinked = try notice(.antigravity, antigravity)
        try check(relinked == second, "linking again after removal delivers a fresh reference")
        let freshAGY = UUID().uuidString.lowercased()
        let agyInput = try JSONEncoder().encode(["conversationId": freshAGY])
        let agyFirst = try SessionLinkHook.response(agent: .antigravity, input: agyInput, preferences: defaults,
                                                    deliveryDirectory: directory, callerDirectory: callerDir)
        let agyText = (agyFirst["injectSteps"] as? [[String: [String: String]]])?.first?["systemMessage"]?["systemMessage"]
        try check(agyText?.contains("caller_context ") == true && agyText?.contains("no linked sessions") == false,
                  "an unlinked Antigravity conversation receives caller_context without a spurious unlink notice")
        try check(agyText?.contains("create_codex_session") == true && agyText?.contains("reply_ref") == true,
                  "the reverse review must identify the originating tool and stable reply")
        for agent in Agent.allCases {
            let id = UUID().uuidString.lowercased()
            let keyRoot = agent == .codex ? callerDir : callerDir.appendingPathComponent("antigravity")
            let caller = keyRoot.appendingPathComponent(id)
            func inject(_ prompt: String) throws -> String? {
                let event = agent == .codex
                    ? ["session_id": id, "hook_event_name": "UserPromptSubmit", "prompt": prompt]
                    : ["conversationId": id, "lastUserInput": prompt]
                let response = try SessionLinkHook.response(agent: agent, input: JSONEncoder().encode(event),
                    preferences: defaults, deliveryDirectory: directory, callerDirectory: callerDir, recordWork: true)
                if agent == .codex { return (response["hookSpecificOutput"] as? [String: String])?["additionalContext"] }
                return (response["injectSteps"] as? [[String: [String: String]]])?.first?["systemMessage"]?["systemMessage"]
            }
            let incoming = try inject(IndependentReview.prompt(for: "Check the last change"))
            try check(incoming?.contains("read-only review") == true && incoming?.contains("caller_context") == false &&
                      !FileManager.default.fileExists(atPath: caller.path),
                      "a new incoming review needs no outbound caller context")
            let next = try inject("Summarize the result")
            try check(next?.contains("caller_context ") == true && next?.contains("record_work_summary") == true &&
                      next?.contains("No Auto proposal this turn") == true && FileManager.default.fileExists(atPath: caller.path),
                      "a later user turn restores normal guidance without reviving an expired Auto proposal")
        }
        let cliUUID = UUID().uuidString.lowercased()
        let cliSession = Session(agent: .antigravity, uuid: cliUUID, title: "CLI follow-up",
                                 roots: ["/tmp/demo"], created: Date(), updated: Date(),
                                 archived: false, isChild: false, isSideChat: false,
                                 projectID: "proj", sourceFile: directory, antigravityOrigin: .cli)
        let cliPair = SessionPair("codex/" + UUID().uuidString.lowercased(), cliSession.id)
        let keptPair = SessionPair("codex/" + UUID().uuidString.lowercased(), "antigravity/" + UUID().uuidString.lowercased())
        SessionLinks.save([pair, cliPair, keptPair], in: defaults)
        let reconciled = SessionLinks.reconcile(sessions: library.sessions + [cliSession], in: defaults, directory: directory)
        try check(!cliSession.canLink && cliSession.allowsStoredLink &&
                  reconciled == [cliPair, keptPair] && SessionLinks.pairs(in: defaults) == [cliPair, keptPair],
                  "reconciling links unlinks archived sessions while preserving active Antigravity CLI handoff links")
        let offline = IndexedSessionPair(cliPair, sessionsByID: [cliSession.id: cliSession])
        try check(offline?.codex == nil && offline?.antigravity?.id == cliSession.id && offline?.id == cliPair &&
                  IndexedSessionPair(keptPair, sessionsByID: [:])?.id == keptPair, "missing endpoints remain manageable by pair ID")
        var unresolved = Session(agent: .antigravity, uuid: cliUUID, title: cliSession.title, roots: [],
                                 updated: Date(), archived: false, isChild: false, isSideChat: false,
                                 projectID: cliSession.projectID, sourceFile: directory, antigravityOrigin: .cli)
        let suspended = SessionLinks.reconcile(sessions: [unresolved], in: defaults, directory: directory)
        try check(UsageProject(unresolved) == .unidentified && UsageProject(cliSession) == .project("/tmp/demo"),
                  "missing project information is not a projectless chat")
        let dormant = IndexedSessionPair(cliPair, sessionsByID: [unresolved.id: unresolved])
        try check(suspended.contains(cliPair) && !unresolved.allowsStoredLink && dormant != nil && dormant?.antigravity == nil,
                  "a temporarily unavailable project suspends its link without erasing the pair")
        let recovered = SessionLinks.reconcile(sessions: [cliSession], in: defaults, directory: directory)
        try check(recovered.contains(cliPair) && IndexedSessionPair(cliPair, sessionsByID: [cliSession.id: cliSession])?.antigravity != nil,
                  "a restored project reactivates its existing pair")
        unresolved.isProjectless = true
        try check(UsageProject(unresolved) == .chats, "explicitly detached chats remain in the Chats bucket")
        let detached = SessionLinks.reconcile(sessions: [unresolved], in: defaults, directory: directory)
        try check(detached == [keptPair], "an explicitly projectless endpoint invalidates the pair")
        try SessionLinks.set(true, pair: cliPair, sessions: [cliSession], in: defaults, directory: directory)
        _ = try SessionLinks.set(false, pair: cliPair, sessions: [cliSession], in: defaults, directory: directory)
        let references = try SessionLinks.references(for: cliSession.link.absoluteString, in: defaults)
        try check(references.isEmpty && SessionLinks.pairs(in: defaults) == [keptPair], "unlinking an offline partner clears its reference only")
        let spacedUsage = AntigravityCLI.readings(from: "Gemini Models\tFive Hour Limit Remaining\t75 %\t2026-12-06T08:50:49Z\n", observed: Date())
        try check(spacedUsage?.gemini.first?.usedPercent == 25, "Antigravity CLI percentage parser trims spaces before percent")
    }

    private static func rejectConflictingTranscript(_ session: Session, cached: TranscriptSnapshot? = nil) throws {
        func rejected(_ checkIdentity: () throws -> Void) throws {
            do {
                try checkIdentity()
                throw CheckFailed("accepted a transcript from another conversation")
            } catch SourceError.unavailable(let message) {
                try check(!message.contains(session.uuid) && !message.contains(session.sourceFile.path),
                          "identity failures must not reveal paths or session identifiers")
            }
        }
        try rejected { try session.verifyCodexTranscriptIdentity() }
        try rejected { _ = try TranscriptSnapshot.load(session, cached: cached) }
        try rejected { _ = try CodexSource.messages(in: session) }
    }

    static func codexTranscriptKeyOrder() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sessions = home.appendingPathComponent(".codex/sessions")
        try fm.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        let id = UUID().uuidString.lowercased()
        let file = sessions.appendingPathComponent("rollout-" + id + ".jsonl")
        let answer = String(repeating: "A long, valid answer. ", count: 500)
        let lines = [
            #"{"type":"session_meta","payload":{"id":"\#(id)"}}"#,
            #"{"type":"event_msg","payload":{"type":"user_message","message":"Question"}}"#,
            #"{"timestamp":"2026-12-22T12:00:00Z","ordinal":42,"type":"compacted","payload":{"replacement_history":[{"type":"response_item","payload":{"type":"message","role":"assistant","content":"\#(answer)"}}]}}"#,
            #"{"type":"response_item","payload":{"type":"function_call_output","output":"\#(answer)","data":{"type":"message","role":"user"}}}"#,
            #"{"payload":{"metadata":"\#(answer)","turn_id":"current"},"type":"turn_context"}"#,
            #"{"payload":{"content":[{"text":"\#(answer)","type":"output_text"}],"role":"assistant","type":"message"},"type":"response_item"}"#,
            #"{"payload":{"message":"\#(answer)","type":"agent_message"},"type":"event_msg"}"#
        ]
        try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        let session = Session(agent: .codex, uuid: id, title: "Fixture", roots: [], created: nil, updated: Date(),
                              archived: false, isChild: false, isSideChat: false, projectID: nil, sourceFile: file)
        let transcript = try CodexSource.transcript(in: session, turn: "current", answer: answer)
        try check(transcript.messages.map(\.text) == ["Question", answer] && transcript.reply?.text == answer,
                  "decode long messages and the active turn regardless of key order, and deduplicate fallback events")
        let page = try SessionLinkReader.read(session.link.absoluteString, home: home)
        guard let offset = page.nextOffset else { throw CheckFailed("the long reply should span two pages") }
        let rest = try SessionLinkReader.read(session.link.absoluteString, offset: offset, home: home)
        try check(page.messages.count == 2 && page.messages[0].text == "Question" &&
                  rest.messages.count == 1 && rest.nextOffset == nil &&
                  page.messages[1].text + rest.messages[0].text == answer,
                  "return the entire long assistant reply across read_session pages")
        let cached = try TranscriptSnapshot.load(session)
        let different = UUID().uuidString.lowercased()
        for bad in [#""\#(different)""#, "456"] {
            let header = #"{"payload":{"id":\#(bad)},"type":"session_meta"}"#
            try ("\n \r\n" + header + "\n" + lines[1]).write(to: file, atomically: true, encoding: .utf8)
            try rejectConflictingTranscript(session, cached: cached)
        }
        for header in ["", #"{"type":"session_meta","payload":{"source":"desktop"}}"#,
                       #"{"type":"session_meta","payload":{"id":null}}"#,
                       #"{"payload":{"id":"\#(id.uppercased())"},"type":"session_meta"}"#] {
            try (header + "\n" + lines[1]).write(to: file, atomically: true, encoding: .utf8)
            try session.verifyCodexTranscriptIdentity()
            let legacy = try TranscriptSnapshot.load(session, cached: cached)
            try check(legacy.messages.map(\.text) == ["Question"], "read matching and legacy identity headers")
        }
    }

    private static func quotaCacheReplay() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent("quota.jsonl")
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let session = Session(agent: .codex, uuid: UUID().uuidString, title: "Quota", roots: [], created: base,
                              updated: base.addingTimeInterval(500), archived: false, isChild: false, isSideChat: false,
                              projectID: nil, sourceFile: file)
        let cache = ActivityFileCache(directory: home)
        func line(_ i: Int) -> String {
            let date = ISO8601DateFormatter().string(from: base.addingTimeInterval(Double(i * 60)))
            return #"{"type":"event_msg","timestamp":"\#(date)","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","plan_type":"plus","primary":{"used_percent":\#(i * 2),"window_minutes":10080,"resets_at":1800604800}}}}"# + "\n"
        }
        let text = String(repeating: "x", count: 270_000) + "\n" + (-1...3).map(line).joined()
        try text.write(to: file, atomically: true, encoding: .utf8)
        guard let stamp = UsageFileStamp(file) else { throw CheckFailed("missing quota fixture") }
        let first = try cache.read(session, stamp: stamp, quotaSince: base)
        let history = try cache.read(session, stamp: stamp, activityOnly: true)
        let warm = try cache.read(session, stamp: stamp, quotaSince: base)
        try check(history.quotaChanges.isEmpty && history.quotas[10_080]?.planName == nil &&
                  warm.quotaChanges == first.quotaChanges && warm.quotas == first.quotas &&
                  warm.quotaChanges.map(\.usedPercent) == [0, 2, 4, 6] && warm.quotas[10_080]?.planName == "Plus",
                  "recover the recent quota series only from matching local logs, not the activity cache")
        let recent = try cache.read(session, stamp: stamp, quotaSince: base.addingTimeInterval(120))
        try check(recent.quotaChanges.map(\.usedPercent) == [4, 6], "honor the requested quota cutoff")
        var stale = history
        stale.restoreQuotaChanges(Metering())
        try check(stale.quotaChanges.isEmpty && stale.quotas == history.quotas, "do not replace a live report from a mismatched log")
        try (text + line(4)).write(to: file, atomically: true, encoding: .utf8)
        guard let next = UsageFileStamp(file) else { throw CheckFailed("missing extended quota fixture") }
        let more = try cache.read(session, stamp: next, quotaSince: base)
        try check(more.quotaChanges.map(\.usedPercent) == [0, 2, 4, 6, 8], "retain observations once when the session grows")

        let valid = line(0).replacingOccurrences(of: #""used_percent":0"#, with: #""used_percent":0.5"#)
        let malformed = [
            (#""limit_id":"codex""#, #""limit_id":true"#),
            (#""window_minutes":10080"#, #""window_minutes":true"#),
            (#""window_minutes":10080"#, #""window_minutes":9223372036854775807"#),
            (#""used_percent":2"#, #""used_percent":false"#),
            (#""resets_at":1800604800"#, #""resets_at":true"#),
            (#""resets_at":1800604800"#, #""resets_at":-1"#)
        ]
        for (field, invalid) in malformed {
            let fixture = valid + line(1).replacingOccurrences(of: field, with: invalid)
            try fixture.write(to: file, atomically: true, encoding: .utf8)
            let parsed = try CodexSource.usage(in: session)
            let replayed = try CodexSource.recentQuotas(in: session, size: fixture.utf8.count, since: base)
            try check(parsed.quotas[10_080]?.usedPercent == 0.5 && parsed.latestQuotaReport == base &&
                      replayed.quotas == parsed.quotas && replayed.quotaChanges == parsed.quotaChanges,
                      "invalid quota field \(invalid) must not overwrite measured usage on a scan or replay")
        }
    }

    static func codexQuotaRefresh() throws {
        try quotaCacheReplay()
        var observations = Metering()
        let t = Date(timeIntervalSinceReferenceDate: 780_000_000)
        for step in 0...4 {
            let stamp = t.addingTimeInterval(Double(step * 60))
            let item = Quota(minutes: 300, usedPercent: Double(step / 2), resets: t.addingTimeInterval(600), observed: stamp)
            observations.recordQuotas([item], observed: stamp, keepChanges: true)
        }
        let disk = try JSONDecoder().decode(Metering.self, from: JSONEncoder().encode(observations))
        try check(observations.quotaChanges.map(\.usedPercent) == [0, 1, 2] && disk.quotaChanges.isEmpty &&
                  disk.quotas[300] == observations.quotas[300], "Retain changes in memory only, without altering live quota")
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        let week = ["windowDurationMins": 10080, "usedPercent": 0, "resetsAt": 1_800_604_800]
        let codex: [String: Any] = ["limitId": "codex", "primary": week, "secondary": NSNull()]
        let other: [String: Any] = ["limitId": "other", "primary": week, "secondary": NSNull()]
        func read(_ reply: [String: Any]) -> CodexQuotaReport? { CodexQuotaReport(reply: reply, observed: time) }
        for length in [1, 1440, 43200] {
            let custom = ["windowDurationMins": length, "usedPercent": 25]
            try check(read(["rateLimits": ["primary": custom]])?.windows.first?.minutes == length,
                      "Use the actual account period, including nonstandard windows")
        }
        for broken: [String: Any] in [
            ["windowDurationMins": Int.max, "usedPercent": 25],
            ["windowDurationMins": 300, "usedPercent": 25, "resetsAt": -1],
            ["windowDurationMins": true, "usedPercent": false]
        ] {
            try check(read(["rateLimits": ["primary": broken]]) == nil, "Reject malformed live quotas")
        }
        guard let live = read(["rateLimits": other, "rateLimitsByLimitId": ["codex": codex]]) else {
            throw CheckFailed("missing account quota")
        }
        var paid = codex
        paid["planType"] = "plus"
        let paidReport = read(["rateLimitsByLimitId": ["codex": paid]])
        try check(paidReport?.windows.first?.planName == "Plus" && CodexQuotaReport.planName("promax") == "Pro (Max)",
                  "display only recognized Codex plans from the matching account bucket")
        let cached = try JSONEncoder().encode(paidReport?.windows ?? [])
        let restored = try JSONDecoder().decode([Quota].self, from: cached)
        try check(restored == live.windows && !String(decoding: cached, as: UTF8.self).contains("Plus"),
                  "a saved quota must not carry the previous account's plan")
        paid["planType"] = "private-user-info"
        try check(read(["rateLimits": paid])?.windows.first?.planName == nil, "do not leak an unfamiliar plan string")
        try check(live.windows.count == 1 && live.windows.first?.remainingPercent == 100 &&
                  live.windows.first?.resets == time.addingTimeInterval(604800), "select the Codex account bucket and convert used to remaining")
        try check(read(["rateLimits": codex]) != nil && read(["rateLimits": other]) == nil &&
                  read(["rateLimits": ["primary": ["usedPercent": 12]]]) == nil,
                  "recognize legacy Codex responses and reject results without a usable window")
        for secondary: [String: Any] in [["usedPercent": 12], ["usedPercent": 12, "windowDurationMins": NSNull()]] {
            let partial = read(["rateLimits": ["primary": week, "secondary": secondary]])
            try check(partial?.windows == live.windows, "keep a valid week when another window omits its period")
        }
        try check(read(["rateLimits": ["primary": week]])?.windows == live.windows,
                  "keep a valid week when the other window is omitted")
        var library = Library()
        var profile = Profile()
        profile.quotas = [Quota(minutes: 300, usedPercent: 100, resets: nil, observed: time.addingTimeInterval(-1))]
        profile.quotaReportDate = profile.quotas.first?.observed
        library.profiles[.codex] = profile
        live.apply(to: &library)
        read([:])?.apply(to: &library)
        try check(library.profiles[.codex]?.quotas == live.windows, "replace all old windows and preserve the reading after a failed refresh")
        profile.quotas = []
        profile.quotaReportDate = time.addingTimeInterval(1)
        library.profiles[.codex] = profile
        live.apply(to: &library)
        try check(library.profiles[.codex]?.quotas.isEmpty == true, "a newer empty session report supersedes a live reading")
    }

    static func projectConnectionTargets() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = home.appendingPathComponent("antigravity")
        let projects = home.appendingPathComponent("config/projects")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let nativeID = UUID().uuidString.lowercased()
        func project(_ id: String, sidecar: String? = nil, folder: URL? = nil) throws -> AntigravitySource.FolderConfig {
            var record: [String: Any] = ["id": id, "projectResources": ["resources": [["folderUri": (folder ?? home).absoluteString]]]]
            if let sidecar { record["sidecar"] = ["sidecarId": sidecar] }
            return try JSONDecoder().decode(AntigravitySource.FolderConfig.self, from: JSONSerialization.data(withJSONObject: record))
        }
        func resolve(_ records: [AntigravitySource.FolderConfig], enabled: Set<String> = []) -> DesktopProjectConnection {
            DesktopProjectConnection.resolve(records, paths: [home.path], enabled: enabled, root: root, revision: nil)[home.path]!
        }
        let leftover = try project(UUID().uuidString.lowercased(), sidecar: "concertino-" + nativeID)
        let native = try project(nativeID)
        let foreign = try project(UUID().uuidString.lowercased(), sidecar: "another-automation")
        try check(resolve([leftover]) == .missing && resolve([leftover, leftover]) == .missing,
                  "a deleted or disabled connection leaves no project to restore from automation alone")
        try check(resolve([leftover], enabled: [leftover.id]) == .missing,
                  "an enabled copy is not a binding to its original project")
        try check(resolve([leftover], enabled: [nativeID]) == .recoverable(nativeID),
                  "an explicitly enabled original may still be recovered on Connect")
        try check(resolve([leftover, leftover], enabled: [nativeID]) == .conflict, "ambiguous copies do not trigger project recovery")
        let elsewhere = try project(UUID().uuidString.lowercased(), sidecar: "concertino-" + nativeID, folder: root)
        try check(resolve([leftover, elsewhere], enabled: [nativeID]) == .conflict,
                  "copies of the same automation in different folders must also block recovery")
        try check(resolve([]) == .missing && resolve([foreign]) == .conflict, "distinguish missing projects from existing automation owners")
        for state in [resolve([]), resolve([leftover]), resolve([foreign])] {
            do {
                _ = try state.connectionTarget()
                throw CheckFailed("an unavailable Connect action must explain the issue")
            } catch let error as SourceError {
                try check(error.localizedDescription == state.unavailableReason, "Connect should report the current blocker")
            }
        }
        let target = try resolve([leftover, native]).connectionTarget()
        try check(target == nativeID, "retry after adding the folder connects to its native project")
        let secondNative = try project(UUID().uuidString.lowercased())
        try check(resolve([leftover, secondNative]) == .available(secondNative.id),
                  "re-adding this folder under another ID supersedes the old automation copy")
        try check(resolve([native, secondNative]) == .conflict, "never guess between two matching projects")
        let ownerFile = projects.appendingPathComponent(nativeID + ".json")
        try Data("{}".utf8).write(to: ownerFile)
        try check(resolve([leftover], enabled: [nativeID]) == .missing,
                  "a moved or unreadable original must never be restored at the old folder")
    }

    static func projectDisconnect() throws {
        let config = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: config) }
        let file = config.appendingPathComponent("config.json")
        let id = UUID().uuidString.lowercased(), name = "concertino-" + id
        try check(DesktopProjectConnection.isFirstAuthorization(id: id, config: config), "First authorization without a sidecar")
        try Data("invalid".utf8).write(to: file)
        try check(!DesktopProjectConnection.isFirstAuthorization(id: id, config: config),
                  "Unknown legacy settings cannot opt in")
        let entry: [String: Any] = ["projectId": id, "enabled": true, "custom": "keep"]
        let settings: [String: Any] = ["sidecars": [name: entry, "other": entry], "theme": "light"]
        try JSONSerialization.data(withJSONObject: settings).write(to: file)
        let folder = config.appendingPathComponent("sidecars/" + name)
        let projects = config.appendingPathComponent("projects")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        let projectFile = projects.appendingPathComponent(id + ".json")
        let originalGrants = ["allow": ["mcp(concertino/read_session)", "command(git status)"],
                              "deny": ["command(rm)"], "ask": ["mcp(another/tool)"]]
        let project: [String: Any] = ["id": id, "other": "preserved",
            "permissionGrants": ["v2Migrated": true, "permissionGrants": originalGrants] as [String: Any]]
        let legacyRead = "mcp(concertino/linked_sessions)"
        var legacy = originalGrants
        legacy["allow"]?.append(legacyRead)
        var legacyProject = project
        legacyProject["permissionGrants"] = ["v2Migrated": true, "permissionGrants": legacy] as [String: Any]
        try JSONSerialization.data(withJSONObject: legacyProject).write(to: projectFile)
        try JSONEncoder().encode([legacyRead]).write(to: folder.appendingPathComponent("concertino-managed-grants.json"))
        try check(ProjectMCPGrants.hasManagedReadGrants(project: id, config: config), "detect older Concertino-owned read grants")
        try ProjectMCPGrants.set(true, project: id, config: config)
        try ProjectMCPGrants.set(true, project: id, config: config)
        let enabled = try JSONDecoder().decode(AntigravitySource.FolderConfig.self, from: Data(contentsOf: projectFile))
        let allow = enabled.permissionGrants?.permissionGrants?.allow ?? []
        try check(Set(allow) == Set(ProjectMCPGrants.rules + (originalGrants["allow"] ?? [])) && allow.count == 4 &&
                  !ProjectMCPGrants.hasManagedReadGrants(project: id, config: config),
                  "Update should remove only earlier automatic reads and retain explicitly permitted tools")
        try DesktopProjectConnection.disable(id: id, in: config)
        try DesktopProjectConnection.disable(id: id, in: config)
        try check(!DesktopProjectConnection.isFirstAuthorization(id: id, config: config) &&
                  DesktopProjectConnection.isFirstAuthorization(id: UUID().uuidString, config: config),
                  "Reconnect is not a new authorization and does not change manual review choices")
        let restored = try JSONSerialization.jsonObject(with: Data(contentsOf: projectFile)) as? NSDictionary
        try check(restored == project as NSDictionary, "Disconnect should preserve existing user permissions and project settings")
        let updated = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? NSDictionary
        var disabled = entry
        disabled["enabled"] = false
        let expected: NSDictionary = ["sidecars": [name: disabled, "other": entry], "theme": "light"]
        try check(updated == expected, "Disconnect must change only the chosen project's enabled preference")
        try JSONSerialization.data(withJSONObject: ["id": id, "permissionGrants": NSNull()]).write(to: projectFile)
        try ProjectMCPGrants.set(true, project: id, config: config)
        let explicitNull = try JSONDecoder().decode(AntigravitySource.FolderConfig.self, from: Data(contentsOf: projectFile))
        try check(explicitNull.permissionGrants?.permissionGrants?.allow == ProjectMCPGrants.rules,
                  "treat null permissions as an unset configuration without granting arbitrary reads")

        let helper = config.appendingPathComponent("install.py")
        try "raise SystemExit(2)".write(to: helper, atomically: true, encoding: .utf8)
        do {
            try DesktopProjectConnection.install(path: config.path, id: id, helper: helper)
            throw CheckFailed("Saving configuration without a ready worker should report a connection failure")
        } catch SourceError.unavailable(let reason) {
            try check(reason.contains("configuration was saved") && reason.contains("did not respond"),
                      "Distinguish saved configuration from an active connection")
        }
    }

    static func linksAndHistory() throws {
        var pacific = Calendar(identifier: .gregorian)
        pacific.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let iso = ISO8601DateFormatter()
        let now = iso.date(from: "2026-11-03T04:30:00Z")!
        var days = TokenActivity(asOf: now, calendar: pacific)
        let beforeMidnight = iso.date(from: "2026-11-01T06:59:59Z")!
        let midnight = iso.date(from: "2026-11-01T07:00:00Z")!
        let repeatedHour = iso.date(from: "2026-11-01T09:30:00Z")!
        var seen: Set<String> = []
        let event = UsageEvent(date: repeatedHour, tokens: 19, requestID: "same-request")
        var profile = Profile()
        profile.events = [UsageEvent(date: beforeMidnight, tokens: 2, requestID: nil),
                          UsageEvent(date: midnight, tokens: 3, requestID: nil), event,
                          UsageEvent(date: repeatedHour.addingTimeInterval(1), tokens: 7, requestID: nil)]
        let dayStart = pacific.startOfDay(for: repeatedHour)
        try check(profile.tokens(since: dayStart, through: repeatedHour, includingStart: true) == 22 &&
                  profile.tokens(since: dayStart, through: midnight, includingStart: true) == 3,
                  "Today includes local midnight and the refresh instant, even on a DST change")
        days.add([UsageEvent(date: days.dates[0], tokens: 1, requestID: nil),
                  UsageEvent(date: days.dates[0].addingTimeInterval(-1), tokens: 100, requestID: nil),
                  UsageEvent(date: beforeMidnight, tokens: 2, requestID: nil),
                  UsageEvent(date: midnight, tokens: 3, requestID: nil), event, event,
                  UsageEvent(date: now.addingTimeInterval(10), tokens: 200, requestID: nil)], seen: &seen)
        days.remaining(through: nil)
        try check(days.dates.count == 371 && pacific.component(.weekday, from: days.dates[0]) == 2, "an earlier event adds a whole local Monday-aligned week")
        try check(days.tokens[pacific.startOfDay(for: beforeMidnight)] == 2 && days.tokens[midnight] == 22 &&
                  days.tokens.values.reduce(0, +) == 125, "local midnight, DST, events before the indexed start and request deduplication")
        try check(days.coverage(on: days.today) == .complete && days.tokens[days.today, default: 0] == 0,
                  "readable history can report a genuine zero-token day")
        let olderDay = days.recentWeeks(42).dates[0]
        days.add([UsageEvent(date: olderDay, tokens: 11, requestID: nil)], seen: &seen)
        days.markIncomplete(from: olderDay, through: olderDay)
        days.remaining(through: olderDay)
        let narrow = days.recentWeeks(26), wide = days.recentWeeks(42)
        try check(narrow.dates == Array(wide.dates.suffix(182)) && narrow.today == wide.today &&
                  narrow.tokens.values.reduce(0, +) == 24 && wide.tokens.values.reduce(0, +) == 35,
                  "widening adds earlier whole weeks and totals only the displayed dates")
        try check(!narrow.isLoading && !narrow.isIncomplete && wide.isLoading && wide.isIncomplete,
                  "unread or unavailable older history only affects summaries that include it")
        let earlier = wide.recentWeeks(26, endingWeeksAgo: 16)
        try check(earlier.dates.first == olderDay && earlier.tokens.values.reduce(0, +) == 11 &&
                  earlier.dates.last! < wide.today, "paging to earlier weeks excludes newer tokens")
        let extended = TokenActivity(asOf: now, calendar: pacific, earliestRecord: now.addingTimeInterval(-450 * 86400))
        try check(extended.dates.count > 364 && extended.dates.first! <= now.addingTimeInterval(-450 * 86400),
                  "retained history can extend beyond a year")
        var santiago = Calendar(identifier: .gregorian)
        santiago.timeZone = TimeZone(identifier: "America/Santiago")!
        let midnightShift = iso.date(from: "2026-09-06T12:00:00Z")!
        let farPast = Date.distantPast
        var bounded = TokenActivity(asOf: midnightShift.addingTimeInterval(4 * 86400), calendar: santiago, earliestRecord: farPast)
        bounded.add([UsageEvent(date: midnightShift, tokens: 13, requestID: nil)], seen: &seen)
        let shiftedDay = santiago.startOfDay(for: midnightShift)
        try check(bounded.dates.count == 520 * 7 && bounded.dates.allSatisfy { santiago.startOfDay(for: $0) == $0 } &&
                  bounded.dates.contains(shiftedDay) && bounded.tokens[shiftedDay] == 13,
                  "bound the calendar and keep represented dates aligned on midnight DST changes")
        let id = "00000000-0000-4000-8000-000000000001"
        for address in ["concertino://session/unknown/" + id, "concertino://session/codex/oops",
                        "concertino://session/antigravity/" + id + "/extra", "https://session/codex/" + id] {
            try check(Session.id(from: URL(string: address)!) == nil, "invalid deep link")
        }
        let pair = SessionPair("codex/" + id, "antigravity/" + id)
        try check(tryDecodedPair(pair) == pair && pair.partner(of: "codex/" + id) == "antigravity/" + id, "durable symmetric pairing")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let history = #"{"preferredAccountKey":"a","accounts":{"a":[{"name":"group A","windowMinutes":300,"entries":[{"capturedAt":"2025-01-01T00:00:00Z","usedPercent":15}]}],"b":[{"windowMinutes":300,"entries":[{"capturedAt":"2025-01-02T00:00:00Z","usedPercent":99}]}]}}"#
        try Data(history.utf8).write(to: file)
        let q = QuotaHistory.read(file, through: Date(timeIntervalSince1970: 1_750_000_000))
        try check(q.count == 1 && q.first?.usedPercent == 15 && q.first?.group == "group A", "quota records preserve account and model")
        try check(q.first?.remainingPercent == 85, "saved usage records yield the remaining quota")
        let sample = #"{"capturedAt":"2025-01-01T00:00:00Z","usedPercent":15}"#
        let saved = """
        {"preferredAccountKey":"__unscoped__","accounts":{"renamed":[{"name":"other","windowMinutes":300,"entries":[\(sample)]}]},
         "unscoped":[
          {"name":"monthly","windowMinutes":43200,"entries":[
            {"capturedAt":"2025-02-01T00:00:00.500Z","resetsAt":"2025-02-28T00:00:00Z","usedPercent":29},
            \(sample),{"capturedAt":"2026-01-01T00:00:00Z","usedPercent":99},
            {"capturedAt":"2025-02-02T00:00:00Z","usedPercent":false},
            {"capturedAt":"2025-02-03T00:00:00Z","usedPercent":101}]},
          {"name":"Gemini","windowMinutes":120,"entries":[\(sample)]},
          {"name":"Claude","windowMinutes":120,"entries":[{"capturedAt":"2025-01-01T00:00:00Z","usedPercent":73}]},
          {"name":"unknown","windowMinutes":0,"entries":[\(sample)]},
          {"windowMinutes":-10,"entries":[\(sample)]},{"windowMinutes":\(Int.max),"entries":[\(sample)]},
          {"windowMinutes":true,"entries":[\(sample)]},{"windowMinutes":5.7,"entries":[\(sample)]},
          {"windowMinutes":9223372036854775808,"entries":[\(sample)]}]}
        """
        func imported(_ document: String) throws -> [Quota] {
            try Data(document.utf8).write(to: file)
            return QuotaHistory.read(file, through: Date(timeIntervalSince1970: 1_750_000_000))
        }
        let anonymous = try imported(saved)
        try check(anonymous.map(\.group) == ["monthly", "Gemini", "Claude"] &&
                  anonymous.map(\.minutes) == [43_200, 120, 120] && anonymous.map(\.remainingPercent) == [71, 85, 27] &&
                  anonymous.first?.resets == ISO8601DateFormatter().date(from: "2025-02-28T00:00:00Z"),
                  "an explicit unscoped report keeps each valid model window and its latest eligible reading")
        for preference in [#""preferredAccountKey":"old","#, ""] {
            let legacy = try imported(saved.replacingOccurrences(of: #""preferredAccountKey":"__unscoped__","#, with: preference))
            try check(legacy.map(\.group) == ["other"], "old or absent keys retain the single-account fallback")
        }
        let suite = "ConcertinoQuotaChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let observed = Date(timeIntervalSince1970: 1_750_000_000)
        let mixed = """
        Gemini Models\tWeekly Limit Remaining\t73%\t2026-12-03T10:42:26Z
        Claude and GPT models\tWeekly Limit Remaining\t3%
        Gemini Models\tFive Hour Limit Remaining\t100%\t2026-11-29T11:34:23.123Z
        """
        let cli = AntigravityCLI.readings(from: mixed, observed: observed)
        try check(cli?.gemini.map(\.remainingPercent) == [100, 73] && cli?.gemini.map(\.minutes) == [300, 10080] &&
                  cli?.gemini.allSatisfy { $0.group == "Gemini" && $0.resets != nil && $0.observed == observed } == true,
                  "read the Gemini CLI windows with their remaining percentages and reset times")
        try check(cli?.claude.map(\.remainingPercent) == [3] && cli?.claude.first?.resets == nil &&
                  cli?.claude.first?.group == "Claude + GPT", "a shared pool has its own weekly quota and reset")
        try check(AntigravityCLI.readings(from: "Sign in to continue", observed: observed) == nil &&
                  AntigravityCLI.readings(from: "Gemini\tWeekly Limit Remaining\t101%", observed: observed) == nil,
                  "an unsuccessful quota query leaves the saved reading intact")
        try check(AntigravityCLI.readings(from: "Claude and GPT models\tWeekly Limit Remaining\t12%", observed: observed)?.gemini == [],
                  "a valid report with no Gemini window replaces the previous report")
        try check(AntigravityCLI.readings(from: "gemini\tWeekly Limit Remaining\t0%", observed: observed)?.gemini.map(\.remainingPercent) == [0],
                  "a partial Gemini report preserves a real zero")
        let report = """
        {"command":{"data":{"description":"Your individual tier","groups":[
          {"name":"Other models","buckets":[{"window":"5h","remaining_fraction":0.40}]},
          {"name":"Claude and GPT models","buckets":[
            {"window":"weekly","remaining_fraction":0.34,"reset_time":"2026-12-18T17:12:03Z"},
            {"window":"5h","remaining_fraction":1}]},
          {"name":"Gemini Models","buckets":[
            {"window":"weekly","remaining_fraction":0,"reset_time":"2026-12-15T18:40:00.627Z"},
            {"window":"5h","remaining_fraction":0.85,"reset_time":"2026-12-15T14:00:00Z"}]}
        ]}}}
        """
        let structured = AntigravityCLI.readings(from: report, observed: observed)
        try check(structured?.gemini.map(\.remainingPercent) == [85, 0] &&
                  structured?.gemini.allSatisfy { $0.planName == nil && $0.resets != nil && $0.group == "Gemini" } == true,
                  "structured readings use fractions and machine window names without inferring a tier")
        try check(structured?.claude.map(\.minutes) == [300, 10080] && structured?.claude.map(\.remainingPercent) == [100, 34] &&
                  structured?.claude.first?.resets == nil && structured?.claude.last?.resets != nil &&
                  structured?.claude.last?.resets != structured?.gemini.last?.resets, "independent Claude periods and reset dates")
        for value in ["1.2", "-1", "null", #""invalid""#] {
            let damaged = report.replacingOccurrences(of: "0.34", with: value)
            let parsed = AntigravityCLI.readings(from: damaged, observed: observed)
            try check(parsed?.gemini == structured?.gemini && parsed?.claude.map(\.minutes) == [300],
                      "a bad optional quota must not erase valid readings")
        }
        let invalid = #"{"command":{"data":{"groups":[{"name":"Claude","buckets":[{"window":"5h","remaining_fraction":8}]}]}}}"#
        try check(AntigravityCLI.readings(from: invalid, observed: observed) == nil,
                  "an invalid report must not replace the last good readings")
        let separate = mixed + "\nClaude Models\tFive Hour Limit Remaining\t0%\nGPT Models\tWeekly Limit Remaining\t75%"
        let dedicated = AntigravityCLI.readings(from: separate, observed: observed)
        try check(dedicated?.claude.map(\.remainingPercent) == [0] && dedicated?.claude.first?.group == "Claude",
                  "do not fill gaps in dedicated Claude quota with another pool")
        let explicit = report.replacingOccurrences(of: #""description":"Your individual tier""#, with: #""plan_name":"Google AI Pro""#)
        try check(AntigravityCLI.readings(from: explicit, observed: observed)?.gemini.first?.planName == "AI Pro" &&
                  AntigravityCLI.readings(from: report.replacingOccurrences(of: "0.85", with: "85"), observed: observed) == nil,
                  "an explicit plan is distinct from a model and invalid fractions never replace the saved data")
        let tier = explicit.replacingOccurrences(of: "plan_name", with: "plan_tier")
        try check(AntigravityCLI.readings(from: tier, observed: observed)?.gemini.first?.planName == "AI Pro",
                  "accept a tier when reported by the CLI")
        let unknown = tier.replacingOccurrences(of: #""Google AI Pro""#, with: #"{"type":"other"}"#)
        try check(AntigravityCLI.readings(from: unknown, observed: observed) == structured,
                  "an unexpected subscription shape must not drop the live quota")
        let header = "\u{1b}[1mAntigravity CLI 1.5.30\u{1b}[0m\r\n"
        let account = header + "    demo@example.invalid"
        func startup(_ text: String) -> String? { AntigravityCLI.startupPlan(in: Data(text.utf8)) }
        try check(startup(account + " (Google AI Pro)\r\nGemini 4 Neon (High)") == "AI Pro" &&
                  startup(account + "\r\nGemini Pro (High)\u{1B}[3A\r\u{1B}[24C (Google AI Ultra)") == "AI Ultra" &&
                  startup(account + " (\u{1B}[1mGoogle AI Plus\u{1B}[0m)") == "AI Plus" &&
                  startup(account + " (Free)") == "Free",
                  "read both the initial and late-painted account tier without retaining the account line")
        try check(startup(account + "\nGemini (Pro)\nUpgrade (Google AI Ultra)\n(Google AI Ultra)") == nil &&
                  startup(account + " upgrade now (Google AI Ultra)") == nil &&
                  startup(header + "(Google AI Pro)") == nil && startup("demo@example.invalid (Google AI Pro)") == nil &&
                  startup(account + " (Google AI Pro") == nil && startup(account + " (Private account)") == nil,
                  "do not label models, upsell text, partial screen updates or unknown plans")
        let legacy = #"{"response":"Gemini\tWeekly Limit Remaining\t72%"}"#
        try check(AntigravityCLI.readings(from: legacy, observed: observed)?.gemini.first?.remainingPercent == 72,
                  "use the tabular response when a CLI envelope lacks structured groups")
        let reset = observed.addingTimeInterval(60)
        let weekly = Quota(minutes: 10080, usedPercent: 70, resets: reset, observed: observed, group: "Gemini", source: "Antigravity CLI")
        let short = Quota(minutes: 300, usedPercent: 10, resets: nil, observed: observed, group: "Gemini", source: "Antigravity.app")
        try check(Quota.savedAntigravityReadings(in: defaults).isEmpty, "no saved quota is unknown")
        defaults.set(try JSONEncoder().encode([weekly]), forKey: "antigravityCLIQuota")
        try check(Quota.savedAntigravityReadings(in: defaults) == [weekly], "read a previous CLI installation's local snapshot")
        defaults.set(try JSONEncoder().encode([short]), forKey: "antigravityDesktopQuota")
        try check(Quota.savedAntigravityReadings(in: defaults) == [short], "use the desktop snapshot with its original observation time")
        defaults.set(try JSONEncoder().encode([Quota]()), forKey: "antigravityDesktopQuota")
        try check(Quota.savedAntigravityReadings(in: defaults).isEmpty, "respect an empty replacement snapshot")
        try check(!weekly.hasEnded(at: observed) && weekly.hasEnded(at: reset) &&
                  !short.hasEnded(at: reset) && short.hasEnded(at: observed.addingTimeInterval(5 * 3600)),
                  "saved windows expire at reset or at the end of their known duration")
        try check(WireMessage(Data([0x12, 0xff, 0xff, 0xff, 0xff, 0x7f])).message(2) == nil, "truncated protobuf length")
    }

    private static func tryDecodedPair(_ pair: SessionPair) -> SessionPair? {
        try? JSONDecoder().decode(SessionPair.self, from: JSONEncoder().encode(pair))
    }

    static func mcpActivity() throws {
        let fm = FileManager.default
        let host = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: host, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: host) }
        let current = UUID().uuidString, older = UUID().uuidString
        func marker(_ build: String, lock: Int32) throws -> FileHandle {
            let file = host.appendingPathComponent(build + "." + UUID().uuidString)
            let fd = open(file.path, O_RDWR | O_CREAT | O_EXCL, 0o600)
            guard fd >= 0 else { throw CheckFailed("could not create a test connection marker") }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            guard flock(fd, lock | LOCK_NB) == 0 else { throw CheckFailed("could not lock a test connection marker") }
            return handle
        }
        func activity() -> MCPConnection.Activity {
            MCPConnection.activity(in: host, currentBuild: current)
        }
        try check(activity() == .inactive, "no handshake")
        // Hold a second observer's shared lock on a leftover marker during the
        // scan. Only the exclusive lock held by a live transport is evidence.
        let observer = try marker(current, lock: LOCK_SH)
        defer { try? observer.close() }
        try check(activity() == .inactive, "overlapping status inspections cannot turn the indicator green")
        let old = try marker(older, lock: LOCK_EX)
        try check(activity() == .otherBuild, "only a different build is still connected")
        let new = try marker(current, lock: LOCK_EX)
        try check(activity() == .mixed, "a current connection cannot hide an older transport")
        try old.close()
        try check(activity() == .current, "an idle marker for the older build does not require an update")
        try new.close()
        try check(activity() == .inactive, "with all transports closed, remaining marker files are inactive")
        func projects() -> MCPConnection.Activity {
            MCPConnection.activity(in: host, currentBuild: current, projectToolsOnly: true)
        }
        // Marker IDs from the original v3 and v4 protocol strings are stable
        // across installations. Both can still serve scoped project requests.
        let v3 = try marker("30CDAA1C-D153-5EC2-9C81-BF74A4076BD5", lock: LOCK_EX)
        try check(activity() == .otherBuild && projects() == .current, "v3 offers project tools only")
        try v3.close()
        let v4 = try marker("7F13A5F1-671F-598A-ACBC-D4057B723174", lock: LOCK_EX)
        defer { try? v4.close() }
        try check(activity() == .otherBuild && projects() == .current, "v4 prompts for reconnect but keeps project access")
        let active = try marker(current, lock: LOCK_EX)
        defer { try? active.close() }
        try check(activity() == .mixed && projects() == .current, "v4 and v5 still share project tools")
        let unknown = try marker(older, lock: LOCK_EX)
        defer { try? unknown.close() }
        try check(projects() == .mixed, "unknown transports cannot authorize project work")
    }

    static func hookReadiness() throws {
        let app = URL(fileURLWithPath: "/Applications/Concertino.app/Contents/MacOS/Concertino")
        let registration = MCPRegistration(executable: app)
        let command = app.path + " --session-hook codex"
        func hook(_ changes: [String: Any] = [:]) -> [String: Any] {
            let base: [String: Any] = ["eventName": "userPromptSubmit", "handlerType": "command",
                "enabled": true, "trustStatus": "trusted", "matcher": NSNull(), "async": false, "command": command]
            return base.merging(changes) { _, value in value }
        }
        func inventory(_ hooks: [[String: Any]], _ changes: [String: Any] = [:]) -> [String: Any] {
            ["errors": [], "warnings": [], "hooks": hooks].merging(changes) { _, value in value }
        }
        let cases: [([String: Any], CodexHookStatus)] = [
            (inventory([hook()]), .trusted),
            (inventory([hook(["trustStatus": "managed"])]), .trusted),
            (inventory([hook(["trustStatus": "untrusted"])]), .needsTrust),
            (inventory([hook(["trustStatus": "modified"])]), .needsTrust),
            (inventory([hook(["enabled": false])]), .disabled),
            (inventory([]), .missing),
            (inventory([hook(["command": "/other" + command])]), .missing),
            (inventory([hook(["command": command + " extra"])]), .missing),
            (inventory([hook(["eventName": "stop"])]), .missing),
            (inventory([hook(["async": true])]), .unavailable),
            (inventory([hook(["matcher": ""])]), .trusted),
            (inventory([hook(["matcher": "sometimes"])]), .unavailable),
            (inventory([hook(["matcher": ["pattern": "sometimes"]])]), .unavailable),
            (inventory([hook(["trustStatus": "future"])]), .unavailable),
            (inventory([hook()], ["errors": ["invalid configuration"]]), .unavailable),
            (inventory([hook()], ["warnings": ["partial inventory"]]), .unavailable),
            ([:], .unavailable)
        ]
        for (input, expected) in cases {
            let result = registration.codexHookStatus(input)
            try check(result == expected, "Codex hook verdict: expected " + String(describing: expected))
            for active in [true, false] {
                let clients: [Agent: MCPConnection.Activity] = [.codex: .current, .antigravity: active ? .current : .inactive]
                let link = ProjectLinkStatus(hook: result, registeredClients: clients)
                try check((link == .connected) == (expected == .trusted && active),
                          "project green requires an enabled trusted hook and both current client connections")
            }
        }
        func projectLink(_ clients: [Agent: MCPConnection.Activity]) -> ProjectLinkStatus {
            ProjectLinkStatus(hook: .trusted, registeredClients: clients)
        }
        try check(projectLink([.codex: .inactive, .antigravity: .current]) == .connected,
                  "registered Codex can start on demand")
        try check(projectLink([.antigravity: .current]) == .waitingForClients
                  && projectLink([.codex: .current]) == .waitingForClients,
                  "both clients require a ready registration")
        for stale in [MCPConnection.Activity.otherBuild, .mixed] {
            try check(projectLink([.codex: .inactive, .antigravity: stale]) == .otherBuild(.antigravity)
                      && projectLink([.codex: stale, .antigravity: .current]) == .otherBuild(.codex),
                      "an incompatible transport identifies its client even when a compatible one also exists")
        }
        let quoted = MCPRegistration(executable: URL(fileURLWithPath: "/space and 'quote/Concertino"))
        let installed = #"'/space and '"'"'quote/Concertino' --session-hook codex"#
        try check(quoted.codexHookStatus(inventory([hook(["command": installed])])) == .trusted,
                  "recognize installer-quoted paths with spaces and apostrophes")
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let actual = dir.appendingPathComponent("installed app"), alias = dir.appendingPathComponent("shortcut")
        try Data().write(to: actual)
        try fm.createSymbolicLink(at: alias, withDestinationURL: actual)
        let viaAlias = MCPRegistration(executable: alias)
        let quotedCommand = "'" + actual.path + "' --session-hook codex"
        try check(viaAlias.codexHookStatus(inventory([hook(["command": quotedCommand])])) == .trusted,
                  "recognize the same installation behind a filesystem alias")
        let peer = MCPRegistration(home: dir, executable: alias)
        let clients: [Agent: MCPConnection.Activity] = [.codex: .current, .antigravity: .current]
        func verifyPeer(_ expected: AntigravityHookStatus) throws {
            let status = peer.antigravityHookStatus()
            let link = ProjectLinkStatus(hook: .trusted, registeredClients: clients, antigravityHook: status)
            try check(status == expected && link == (expected == .ready ? .connected : .antigravityHookIssue(expected)),
                      "an active MCP transport cannot conceal a broken Antigravity hook")
        }
        try verifyPeer(.missing)
        try fm.createDirectory(at: peer.antigravityHookFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let valid: [String: Any] = ["type": "command", "command": "'" + actual.path + "' --session-hook antigravity"]
        let old: [String: Any] = ["type": "command", "command": "/obsolete/Concertino --session-hook antigravity"]
        for (handlers, expected) in [([valid], AntigravityHookStatus.ready), ([old], .unavailable),
                                     ([valid, old], .unavailable), ([valid.merging(["enabled": false]) { $1 }], .disabled),
                                     ([valid.merging(["async": true]) { $1 }], .unavailable)] {
            try JSONSerialization.data(withJSONObject: ["concertino-linked-sessions": ["PreInvocation": handlers]])
                .write(to: peer.antigravityHookFile, options: .atomic)
            try verifyPeer(expected)
        }
        try Data("{".utf8).write(to: peer.antigravityHookFile)
        try verifyPeer(.unavailable)
        let unsupported = MCPRegistration(executable: app, codexCommand: URL(fileURLWithPath: "/usr/bin/false"))
        let folders = ["/tmp/one", "/tmp/two"]
        try check(unsupported.codexHookStatuses(in: folders) == [folders[0]: .unavailable, folders[1]: .unavailable],
                  "a failed Codex query leaves every requested folder unverified")
    }

    static func hookQueryRecovery() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let one = dir.appendingPathComponent("one").path, two = dir.appendingPathComponent("two").path
        let config = dir.appendingPathComponent("config.toml")
        var clock = ContinuousClock.now
        var batches: [Set<String>] = []
        var replies: [String: CodexHookStatus] = [two: .trusted]
        let reader = CodexHookReader(config: config, now: { clock }) { folders in
            batches.append(Set(folders))
            clock = clock.advanced(by: .seconds(4)) // Simulate time spent querying Codex.
            return replies.filter { folders.contains($0.key) }
        }
        let first = await reader.statuses(for: [one, two])
        try check(first == [one: .unavailable, two: .trusted], "an incomplete reply only affects the missing project")
        clock = clock.advanced(by: .seconds(9))
        _ = await reader.statuses(for: [one, two])
        try check(batches == [[one, two]], "ordinary polls wait ten seconds from completion of the failed query")
        clock = clock.advanced(by: .seconds(1))
        replies[one] = .unavailable
        _ = await reader.statuses(for: [one, two])
        _ = await reader.statuses(for: [one])
        try check(batches == [[one, two], [one]], "repeated failures renew the interval only for the affected project")
        clock = clock.advanced(by: .seconds(10))
        replies[one] = .trusted
        let recovered = await reader.statuses(for: [one, two])
        clock = clock.advanced(by: .seconds(60))
        _ = await reader.statuses(for: [one, two])
        try check(recovered == [one: .trusted, two: .trusted] && batches == [[one, two], [one], [one]],
                  "recover on the open page, and keep confirmed hook verdicts cached")
        replies[one] = .unavailable
        _ = await reader.statuses(for: [one], recheck: true)
        replies[one] = .disabled
        try Data().write(to: config)
        let edited = await reader.statuses(for: [one])
        try check(edited[one] == .disabled && batches.count == 5,
                  "explicit rechecks and configuration edits bypass the interval")

        // Settings can force a new check while the project list is still awaiting
        // an earlier batched query. Finish the older request last, without sleeps.
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (release, resume) = AsyncStream<Void>.makeStream()
        let overlapping = CodexHookReader(config: config, asyncQuery: { folders in
            if folders.contains(two) {
                signal.finish()
                for await _ in release {}
                return [one: .needsTrust, two: .disabled]
            }
            return [one: .trusted]
        })
        let pending = Task { await overlapping.statuses(for: [one, two]) }
        for await _ in started {}
        let verified = await overlapping.statuses(for: [one], recheck: true)
        resume.finish()
        let earlier = await pending.value
        let after = await overlapping.statuses(for: [one, two])
        try check(verified[one] == .trusted && earlier == [one: .trusted, two: .disabled] && after == earlier,
                  "a delayed hook check cannot overwrite a later recheck or lose another folder's result")
    }

    static func mcpRegistration() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        let appPath = "Concertino.app/Contents/MacOS/Concertino"
        let new = home.appendingPathComponent("new/" + appPath)
        let old = home.appendingPathComponent("old/" + appPath)
        let cli = ProcessInfo.processInfo.environment["CONCERTINO_TEST_CODEX"].map { URL(fileURLWithPath: $0) }
        let setup = MCPRegistration(home: home, executable: new, codexHome: home.appendingPathComponent(".codex"), codexCommand: cli)
        let moved = MCPRegistration(home: home, executable: old, codexHome: home.appendingPathComponent(".codex"), codexCommand: cli)
        // Viewing status must work without executing even a configuration-only Codex subprocess.
        let passive = MCPRegistration(home: home, executable: new, codexHome: home.appendingPathComponent("passive"),
                                      codexCommand: URL(fileURLWithPath: "/usr/bin/false"))
        let config = passive.configFile(.codex)
        try fm.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        let passiveTOML = """
        [mcp_servers."concertino"]
        command = '\(new.path)'
        args = [
          "--mcp", # an inline comment
          'codex',
        ]
        [mcp_servers.other]
        command = "other"
        """
        try passiveTOML.write(to: config, atomically: true, encoding: .utf8)
        let inspected = try passive.registration(.codex)
        try check(inspected == .ready, "passive status parses user TOML without running Codex")
        let untouched = try String(contentsOf: config, encoding: .utf8)
        try check(untouched == passiveTOML, "inspection preserves the configuration byte for byte")
        try "[broken".write(to: config, atomically: true, encoding: .utf8)
        do {
            _ = try passive.registration(.codex)
            throw CheckFailed("invalid TOML appeared configured")
        } catch MCPRegistration.Problem.invalid {}
        let inline = "mcp_servers.'concertino' = { command = '\(new.path)', args = ['--mcp', 'codex'] }"
        let disabled = inline.replacingOccurrences(of: " }", with: ", enabled = false }")
        let unrelated = inline.replacingOccurrences(of: "'concertino'", with: "'other'")
        for (toml, expected) in [(inline, MCPRegistrationState.ready), (disabled, .disabled), (unrelated, .missing)] {
            try toml.write(to: config, atomically: true, encoding: .utf8)
            let state = try passive.registration(.codex)
            try check(state == expected, "inspect inline, disabled, and unrelated registrations without starting Codex")
        }
        try "mcp_servers.concertino = { url = 'https://example.test' }".write(to: config, atomically: true, encoding: .utf8)
        do {
            _ = try passive.registration(.codex)
            throw CheckFailed("another server was identified as Concertino")
        } catch MCPRegistration.Problem.conflict {}
        for agent in Agent.allCases where agent == .antigravity || cli != nil {
            let file = setup.configFile(agent)
            let fresh = try setup.registration(agent)
            try check(fresh == .missing && !fm.fileExists(atPath: file.path), "inspection leaves unconfigured client alone")
            let installed = try moved.registration(agent, connect: true)
            let needsRepair = try setup.registration(agent)
            try check(installed == .ready && needsRepair == .repair, "register and detect moved MCP")
            if agent == .codex {
                let toml = """
                # keep this comment
                [mcp_servers.concertino]
                command = "\(old.path)"
                args = ["--mcp"]
                enabled = false
                enabled_tools = ["read_session"]
                tool_timeout_sec = 37
                [mcp_servers.fixture]
                command = "other"
                """
                try toml.write(to: file, atomically: true, encoding: .utf8)
            } else {
                let json: [String: Any] = ["custom": 3, "mcpServers": ["other": ["command": "other"],
                    "concertino": ["command": old.path, "args": ["--mcp"], "disabled": true, "env": ["KEEP": "fixture"]]]]
                try JSONSerialization.data(withJSONObject: json).write(to: file)
            }
            let repaired = try setup.registration(agent, connect: true)
            let verified = try setup.registration(agent)
            let after = try String(contentsOf: file, encoding: .utf8)
            try check(repaired == .ready && verified == .ready && after.contains("other"), "repair and re-read client configuration")
            if agent == .codex {
                try check(after.contains("# keep this comment") && after.contains("read_session") && after.contains("37"), "Codex permissions and timeouts survive repair")
            } else {
                try check(after.contains("KEEP") && after.contains("custom"), "Antigravity settings survive repair")
            }
            _ = try setup.registration(agent, connect: true)
            let again = try String(contentsOf: file, encoding: .utf8)
            try check(after == again, "idempotent registration")
            let collision = agent == .codex ? "[mcp_servers.concertino]\ncommand=\"other\"\n" : #"{"mcpServers":{"concertino":{"serverUrl":"https://example.test"}}}"#
            try collision.write(to: file, atomically: true, encoding: .utf8)
            do {
                _ = try setup.registration(agent, connect: true)
                throw CheckFailed("accepted conflicting MCP registration")
            } catch MCPRegistration.Problem.conflict {}
            let preserved = try String(contentsOf: file, encoding: .utf8)
            try check(preserved == collision, "conflicting entry preserved")
        }
    }

    static func localSmoke() async throws {
        guard ProcessInfo.processInfo.environment["CONCERTINO_CHECK_LOCAL"] == "1" else { return }
        let start = Date(), index = LocalIndex(), library = await index.scan()
        for agent in Agent.allCases {
            guard let profile = library.profiles[agent], profile.available,
                  let session = library.sessions.first(where: { $0.agent == agent && !$0.isChild }) else { throw CheckFailed("missing local adapter \(agent)") }
            let messages = try LocalIndex.messages(for: session)
            let week = profile.tokens(since: TokenActivity.lastSevenDays(through: library.refreshed)[0],
                                      through: library.refreshed, includingStart: true)
            let pricedWindow = profile.apiEstimate.lines.map(\.tokens).reduce(0, +) + profile.apiEstimate.unpricedTokens
            try check(week == profile.recordedWeekTokens && week <= pricedWindow,
                      "monthly price coverage includes the weekly usage")
            let today = profile.tokens(since: Calendar.current.startOfDay(for: library.refreshed),
                                       through: library.refreshed, includingStart: true)
            print("\(agent.rawValue): \(profile.sessions) conversations, \(profile.events.count) usage events, today=\(today), 7d=\(week), quota windows=\(profile.quotas.map(\.minutes)), transcript messages=\(messages.count), warnings=\(profile.issues.count)")
            try check(Session.id(from: session.link) == session.id && !messages.isEmpty, "open local conversation")
        }
        print("Shared projects: \(library.projects.filter { !$0.path.isEmpty && $0.agents.count == 2 }.count), initial scan: \(Date().timeIntervalSince(start)) s")
        let warm = Date()
        _ = await index.scan()
        print("Repeat scan: \(Date().timeIntervalSince(warm)) s")
    }
    static func agentTurnMonitor() throws {
        let fm = FileManager.default
        let support = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: support) }

        let owner = UUID().uuidString.lowercased()
        let activeReq = UUID().uuidString.lowercased()
        let doneReq = UUID().uuidString.lowercased()
        let thread = UUID().uuidString.lowercased()

        // Active Antigravity -> Codex turn holding worker.lock
        let activeJob = support.appendingPathComponent("CodexTurns/Requests/\(owner)/\(activeReq)", isDirectory: true)
        try fm.createDirectory(at: activeJob, withIntermediateDirectories: true)
        try Data(#"{"prompt":"Refactor sidebar into an icon rail","root":"/tmp/demo","model":"gpt-5.4","effort":"high"}"#.utf8)
            .write(to: activeJob.appendingPathComponent("ticket.json"))
        try Data(#"{"thread":"\#(thread)","model":"gpt-5.4"}"#.utf8)
            .write(to: activeJob.appendingPathComponent("progress.json"))
        let lockPath = activeJob.appendingPathComponent("worker.lock").path
        let fd = open(lockPath, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw CheckFailed("acquire mock worker lock") }
        defer { flock(fd, LOCK_UN); close(fd) }

        // An active review may not be forwarded back to the other agent.
        let review = try IndependentReview.prompt(for: "\nInspect layout")
        let ticket = activeJob.appendingPathComponent("ticket.json")
        let saved = try Data(contentsOf: ticket)
        let mockTicket: [String: Any] = ["prompt": review, "root": "/tmp/demo", "independentReview": true]
        try JSONSerialization.data(withJSONObject: mockTicket).write(to: ticket)
        var blocked = false
        do {
            try IndependentReview.checkCaller("concertino://session/codex/" + thread, directory: support)
        } catch { blocked = error.localizedDescription.contains("Return this review") }
        try check(blocked, "a live reviewer must not start a recursive review")
        try IndependentReview.checkCaller("concertino://session/codex/" + owner, directory: support)
        try JSONEncoder().encode(["prompt": review, "root": "/tmp/demo"]).write(to: ticket)
        try IndependentReview.checkCaller("concertino://session/codex/" + thread, directory: support)
        try saved.write(to: ticket)

        // Completed Codex -> Antigravity turn (ticket.json already cleaned up; projectPath lives in receipt.json)
        let doneJob = support.appendingPathComponent("AgentTurns/Requests/\(owner)/\(doneReq)", isDirectory: true)
        try fm.createDirectory(at: doneJob, withIntermediateDirectories: true)
        try Data("desktop".utf8).write(to: doneJob.appendingPathComponent("surface"))
        try Data(#"{"uri":"concertino://session/antigravity/\#(thread)","observedModel":"gemini-4-neon-high","projectPath":"/tmp/ag-project"}"#.utf8)
            .write(to: doneJob.appendingPathComponent("receipt.json"))

        // Backdate the running turn and flood >24 newer completed jobs to ensure active turns are never truncated.
        let olderDate = Date().addingTimeInterval(-3600)
        for name in ["ticket.json", "progress.json", "worker.lock"] {
            try fm.setAttributes([.modificationDate: olderDate], ofItemAtPath: activeJob.appendingPathComponent(name).path)
        }
        try fm.setAttributes([.modificationDate: olderDate], ofItemAtPath: activeJob.path)
        for _ in 0..<26 {
            let filler = support.appendingPathComponent("AgentTurns/Requests/\(owner)/\(UUID().uuidString.lowercased())", isDirectory: true)
            try fm.createDirectory(at: filler, withIntermediateDirectories: true)
            try Data(#"{"uri":"concertino://session/antigravity/\#(thread)","projectPath":"/tmp/filler"}"#.utf8)
                .write(to: filler.appendingPathComponent("receipt.json"))
        }

        // Keep the approval source after clearing prompt text. A finished review may be continued.
        try Data().write(to: doneJob.appendingPathComponent("input"))
        try Data().write(to: doneJob.appendingPathComponent("approval-requested"))
        try Data().write(to: doneJob.appendingPathComponent("independent-review"))
        let approved = AgentTurnMonitor.snapshot(supportDirectory: support, limit: 64).first { $0.requestID == doneReq }
        try check(approved?.isIndependentReview == true && approved?.isSuggestedReview == true && approved?.promptPreview == nil,
                  "retain the source of a completed review without keeping its prompt")
        try IndependentReview.checkCaller("concertino://session/antigravity/" + thread, directory: support)

        // Stopped job with leftover progress/desktop-id and no worker.lock or syncing marker must not appear active.
        let stoppedReq = UUID().uuidString.lowercased()
        let stoppedJob = support.appendingPathComponent("CodexTurns/Requests/\(owner)/\(stoppedReq)", isDirectory: true)
        try fm.createDirectory(at: stoppedJob, withIntermediateDirectories: true)
        try Data(#"{"thread":"\#(thread)"}"#.utf8).write(to: stoppedJob.appendingPathComponent("progress.json"))

        try Data().write(to: stoppedJob.appendingPathComponent("independent-review"))
        let pending = stoppedJob.appendingPathComponent("syncing")
        try Data().write(to: pending)
        try check(AgentTurnMonitor.isReviewing("concertino://session/codex/" + thread, in: support),
                  "a review cannot be forwarded while its native turn is still in progress between polls")
        try fm.removeItem(at: pending)
        try IndependentReview.checkCaller("concertino://session/codex/" + thread, directory: support)

        let pausedReq = UUID().uuidString.lowercased()
        let pausedJob = support.appendingPathComponent("AgentTurns/Requests/\(owner)/\(pausedReq)", isDirectory: true)
        try fm.createDirectory(at: pausedJob, withIntermediateDirectories: true)
        try Data(thread.utf8).write(to: pausedJob.appendingPathComponent("desktop-id"))
        try Data().write(to: pausedJob.appendingPathComponent("syncing"))
        let observerFD = open(pausedJob.appendingPathComponent("observer.lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard observerFD >= 0 else { throw CheckFailed("open mock observer lock") }
        defer { close(observerFD) }
        guard flock(observerFD, LOCK_EX | LOCK_NB) == 0 else { throw CheckFailed("acquire mock observer lock") }
        try check(AgentTurnMonitor.snapshot(supportDirectory: support).first { $0.requestID == pausedReq }?.phase == .syncing,
                  "an observer still following Desktop should be active")
        try AgentTurnWorker.markObservation(in: pausedJob, running: true)
        try check(AgentTurnMonitor.snapshot(supportDirectory: support).first { $0.requestID == pausedReq }?.phase == .running,
                  "a long native turn must remain running after releasing its dispatch lock")
        try AgentTurnWorker.markObservation(in: pausedJob, running: false)
        try check(!AgentTurnWorker.readyToPoll(in: pausedJob), "a live observer should not trigger immediate repeat polls")
        try check(AgentTurnWorker.observedPhase(in: pausedJob) == .syncing,
                  "an active observer with no native activity should report syncing")
        try AgentTurnWorker.markObservation(in: pausedJob, running: true)
        flock(observerFD, LOCK_UN)
        try check(AgentTurnWorker.readyToPoll(in: pausedJob), "resume observation when its worker has exited")
        let paused = AgentTurnMonitor.snapshot(supportDirectory: support, limit: 64).first { $0.requestID == pausedReq }
        try check(paused?.phase == .awaitingRetry && paused?.phase.isActive == false,
                  "an unfinished turn with no observer should wait for a retry")
        for file in [pausedJob, stoppedJob] {
            for item in try fm.contentsOfDirectory(at: file, includingPropertiesForKeys: nil) {
                try fm.setAttributes([.modificationDate: olderDate], ofItemAtPath: item.path)
            }
        }
        let preview = AgentTurnMonitor.snapshot(supportDirectory: support, limit: 3)
        try check(preview.first?.requestID == activeReq &&
                  Set(preview.filter(\.phase.needsAttention).map(\.requestID)) == [pausedReq, stoppedReq],
                  "Older failed and retryable handoffs should precede a burst of completed turns")
        let tomorrow = Date().addingTimeInterval(25 * 3600)
        try check(!AgentTurnMonitor.snapshot(supportDirectory: support, now: tomorrow).contains { $0.requestID == pausedReq },
                  "an orphaned syncing marker must expire from history")
        try check(AgentTurnMonitor.snapshot(supportDirectory: support, now: tomorrow, limit: 64, since: Date().addingTimeInterval(-7200))
                    .contains { $0.requestID == pausedReq },
                  "Insights can include older activity without changing the 24-hour handoff preview")

        let snapshot = AgentTurnMonitor.snapshot(supportDirectory: support)
        try check(snapshot.count == 8 &&
                  snapshot[0].phase == .running &&
                  snapshot[0].requestID == activeReq &&
                  snapshot[0].direction == .antigravityToCodex &&
                  snapshot[0].targetURI == "concertino://session/codex/" + thread &&
                  snapshot[0].promptPreview == "Refactor sidebar into an icon rail",
                  "AgentTurnMonitor should keep long-running active turns ahead of >24 newer completed turns")
        let allSnapshot = AgentTurnMonitor.snapshot(supportDirectory: support, limit: 40)
        let doneSnapshot = allSnapshot.first { $0.requestID == doneReq }
        let stoppedSnapshot = allSnapshot.first { $0.requestID == stoppedReq }
        try check(doneSnapshot?.phase == .completed &&
                  doneSnapshot?.direction == .codexToAntigravity &&
                  doneSnapshot?.model == "gemini-4-neon-high" &&
                  doneSnapshot?.projectPath == "/tmp/ag-project" &&
                  stoppedSnapshot?.phase == .failed && stoppedSnapshot?.phase.isActive == false,
                  "AgentTurnMonitor recovers receipt projectPath and classifies stopped leftover jobs as failed, not syncing")

        // A desktop observer can leave the exact reply anchor without the final
        // receipt. Never infer success from a conversation ID or a linked chat.
        let request = UUID().uuidString.lowercased()
        let job = support.appendingPathComponent("AgentTurns/Requests/\(owner)/\(request)")
        try fm.createDirectory(at: job, withIntermediateDirectories: true)
        try Data(thread.utf8).write(to: job.appendingPathComponent("desktop-id"))
        try Data("desktop".utf8).write(to: job.appendingPathComponent("surface"))
        try Data().write(to: job.appendingPathComponent("independent-review"))
        let anchor = job.appendingPathComponent("desktop-reply.json")
        let hash = ReplyReference.hash("A specific assistant reply")
        func reply(_ id: String, _ step: Int, _ digest: String) throws {
            try JSONSerialization.data(withJSONObject: ["conversation": id, "step": step, "textHash": digest]).write(to: anchor)
        }
        func observed() -> AgentLoopRecord? {
            AgentTurnMonitor.snapshot(supportDirectory: support, limit: 64).first { $0.requestID == request }
        }
        try check(observed()?.phase == .failed, "An orphaned desktop ID is not evidence of a reply")
        try reply(owner, 174, hash)
        try check(observed()?.phase == .failed, "Reject a reply for another conversation")
        try reply(thread, -1, hash)
        try check(observed()?.phase == .failed, "Reject a negative reply step")
        try reply(thread, 174, "invalid")
        try check(observed()?.phase == .failed, "Reject a broken reply fingerprint")
        try reply(thread, 174, hash)
        let answered = observed()
        try check(answered?.phase == .replied && answered?.phase.needsAttention == false &&
                  answered?.isIndependentReview == true && answered?.targetURI == "concertino://session/antigravity/" + thread,
                  "A recorded desktop reply must not be shown as a failed turn")
        let syncing = job.appendingPathComponent("syncing")
        try Data().write(to: syncing)
        try check(observed()?.phase == .awaitingRetry, "The reply must not hide a pending sync")
        try fm.removeItem(at: syncing)
        let ticketFile = job.appendingPathComponent("ticket.json")
        try JSONEncoder().encode(["prompt": "check", "root": "/tmp/sample", "surface": "desktop", "target": owner])
            .write(to: ticketFile)
        try check(observed()?.phase == .failed, "A reply cannot override a conflicting target")
        try fm.removeItem(at: ticketFile)
        try Data("cli".utf8).write(to: job.appendingPathComponent("surface"))
        try check(observed()?.phase != .replied, "A desktop reply cannot confirm a CLI handoff")
        try Data("desktop".utf8).write(to: job.appendingPathComponent("surface"))
        let receiptFile = job.appendingPathComponent("receipt.json")
        try Data(#"{"status":"failed"}"#.utf8).write(to: receiptFile)
        try check(observed()?.phase == .failed, "An explicit failure receipt cannot appear completed")
        try Data(#"{"status":"ended_without_reply"}"#.utf8).write(to: receiptFile)
        try check(observed()?.phase == .endedWithoutReply, "Respect the terminal receipt over a stale reply")
        try Data("{}".utf8).write(to: receiptFile)
        try check(observed()?.phase == .deliveryUnconfirmed, "An incomplete receipt is not proof of completion")
        try fm.removeItem(at: receiptFile)
        try Data("Model mismatch".utf8).write(to: job.appendingPathComponent("error"))
        try check(observed()?.phase == .failed && observed()?.error == "Model mismatch", "Explicit failure wins over reply")
        try Data(#"{"uri":"concertino://session/antigravity/\#(thread)"}"#.utf8)
            .write(to: job.appendingPathComponent("receipt.json"))
        try check(observed()?.phase == .completed, "A final receipt supersedes reply-only evidence")

        // A stale receipt must not switch the row to a different conversation
        // or attach a different project's changes to this week's review.
        for toCodex in [false, true] {
            let directory = toCodex ? "CodexTurns" : "AgentTurns"
            let source = toCodex ? "antigravity" : "codex"
            let destination = toCodex ? "codex" : "antigravity"
            let turn = UUID().uuidString.lowercased()
            let folder = support.appendingPathComponent("\(directory)/Requests/\(owner)/\(turn)")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            if toCodex {
                try JSONEncoder().encode(["thread": thread]).write(to: folder.appendingPathComponent("progress.json"))
            } else {
                try Data(thread.utf8).write(to: folder.appendingPathComponent("desktop-id"))
            }
            let uri = "concertino://session/\(destination)/\(thread)"
            let sender = "concertino://session/\(source)/\(owner)"
            let correct = ["requestID": turn, "callerURI": sender, "uri": uri, "surface": "desktop",
                           "status": "completed", "projectPath": "/tmp/receipt", "observedModel": "fixture"]
            func receiving(_ bytes: Data) throws -> AgentLoopRecord? {
                try bytes.write(to: folder.appendingPathComponent("receipt.json"), options: .atomic)
                return AgentTurnMonitor.snapshot(supportDirectory: support, limit: 64).first { $0.requestID == turn }
            }
            let good = try receiving(JSONEncoder().encode(correct))
            try check(good?.phase == .completed && good?.targetURI == uri && good?.projectPath == "/tmp/receipt",
                      "Keep a verified \(destination) receipt and its project")
            for (field, value) in [("uri", ""), ("uri", sender), ("uri", "concertino://session/\(destination)/\(owner)"),
                                   ("requestID", request), ("callerURI", uri)] {
                var changed = correct
                changed[field] = value
                let row = try receiving(JSONEncoder().encode(changed))
                try check(row?.phase == .deliveryUnconfirmed && row?.targetURI == uri && row?.callerURI == sender
                          && row?.projectPath == nil && row?.model == nil,
                          "Discard foreign \(destination) receipt metadata when \(field) conflicts")
            }
            let partial = try receiving(Data("{".utf8))
            try check(partial?.phase == .deliveryUnconfirmed && partial?.targetURI == uri,
                      "A damaged receipt is not proof of delivery or failure")
        }
    }
}

#if CONCERTINO_PORTABLE_TEST
@main enum CheckRunner {
    // Reuse the compiled test binary as a quota CLI. --help cannot open a
    // browser even if the production launch restriction regresses.
    static func quotaFixture() throws {
        let opener = Process()
        opener.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        opener.arguments = ["--help"]
        opener.standardOutput = FileHandle.nullDevice
        do {
            try opener.run()
        } catch {
            print("Gemini Models\tWeekly Limit Remaining\t61%")
            print("Claude and GPT models\tWeekly Limit Remaining\t45%")
            return
        }
        opener.waitUntilExit()
        throw CheckFailed("quota subprocess was allowed to launch the system URL opener")
    }

    static func main() async {
        do {
            let arguments = Array(CommandLine.arguments.dropFirst())
            if try ConversationTurnChecks.handle(arguments) { return }
            let runner = URL(fileURLWithPath: CommandLine.arguments[0])
            if runner.lastPathComponent == "quota-modern" {
                let fm = FileManager.default
                guard try fm.contentsOfDirectory(atPath: fm.currentDirectoryPath).isEmpty else {
                    throw CheckFailed("Quota probes must run in an empty directory")
                }
                switch arguments {
                case ["--help"]: print(AntigravityReportChecks.commands)
                case ["usage", "--help"]: FileHandle.standardError.write(Data(AntigravityReportChecks.usageHelp.utf8))
                case ["usage", "--output-format", "json"]:
                    print(#"{"groups":[{"name":"Gemini","buckets":[{"window":"5h","remaining_fraction":0.75}]}]}"#)
                default: throw CheckFailed("Unexpected modern quota command")
                }
                return
            }
            if arguments == ["--help"] {
                if runner.lastPathComponent == "quota-stalled-help" { try await Task.sleep(for: .seconds(3)) }
                print("Usage: agy [prompt]\nExamples:\n  usage           Show account quota usage")
                return
            }
            if arguments.first == "usage" { throw CheckFailed("Older clients must never receive positional usage") }
            if arguments == ["--log-file", "/dev/null"] {
                guard isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1,
                      !FileManager.default.createFile(atPath: "forbidden-history", contents: Data()) else { return }
                let output = FileHandle.standardOutput
                if FileManager.default.fileExists(atPath: "needs-input") {
                    output.write(Data("Confirm this folder is trusted?".utf8))
                    try await Task.sleep(for: .seconds(6))
                    return
                }
                output.write(Data("Antigravity CLI 1.5.30\r\ndemo@example.invalid".utf8))
                try await Task.sleep(for: .milliseconds(20))
                output.write(Data("\r\u{1b}[24C (Google AI Pro)\r\n".utf8))
                return
            }
            if arguments.last == "/usage" {
                guard arguments.suffix(2) == ["-p", "/usage"] else { throw CheckFailed("Expected a slash command") }
                if runner.lastPathComponent == "quota-expired" {
                    print("Gemini\tWeekly Limit Remaining\t61%\t2020-01-01T00:00:00Z")
                    return
                }
                if runner.lastPathComponent == "quota-delay" {
                    try await Task.sleep(for: .milliseconds(450))
                    if arguments.contains("--output-format") { exit(2) }
                }
                try quotaFixture()
                return
            }
            let quotas = AntigravityCLI.fetch(using: runner)
            try check(quotas?.gemini.map(\.remainingPercent) == [61] && quotas?.claude.map(\.remainingPercent) == [45],
                      "read both quotas in the same call while blocking the browser launcher")
            do {
                let fm = FileManager.default
                let directory = URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
                try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                defer { try? fm.removeItem(at: directory) }
                let cli = directory.appendingPathComponent("agy")
                try fm.copyItem(at: runner, to: cli)
                let plan = AntigravityCLI.fetchPlan(using: cli, home: directory)
                try check(plan == "AI Pro" && !fm.fileExists(atPath: directory.appendingPathComponent("forbidden-history").path),
                          "a read-only account lookup should see a private terminal and receive no prompt")
                try Data().write(to: directory.appendingPathComponent("needs-input"))
                let start = ContinuousClock.now
                try check(AntigravityCLI.fetchPlan(using: cli, home: directory, timeout: 0.25) == nil &&
                          start.duration(to: .now) < .seconds(3), "stop instead of answering an interactive question")
                let report = AntigravityCLI.fetch(using: cli)
                try check(report?.gemini.map(\.remainingPercent) == [61], "read quota through the /tmp alias without allowing URL launches")
                let modern = directory.appendingPathComponent("quota-modern")
                try fm.copyItem(at: runner, to: modern)
                try check(AntigravityCLI.fetch(using: modern)?.gemini.map(\.remainingPercent) == [75],
                          "Use a confirmed usage subcommand with structured output")
                let expired = directory.appendingPathComponent("quota-expired")
                try fm.copyItem(at: runner, to: expired)
                try check(AntigravityCLI.fetch(using: expired) == nil, "An expired report cannot refresh a saved reading")
                let stalled = directory.appendingPathComponent("quota-stalled-help")
                try fm.copyItem(at: runner, to: stalled)
                let probe = ContinuousClock.now
                try check(AntigravityCLI.fetch(using: stalled, timeout: 0.25) == nil &&
                          probe.duration(to: .now) < .seconds(1.5), "Capability checks must respect the same deadline")
                let delayed = directory.appendingPathComponent("quota-delay")
                try fm.copyItem(at: runner, to: delayed)
                try check(AntigravityCLI.fetch(using: delayed, timeout: 4)?.gemini.map(\.remainingPercent) == [61],
                          "An older CLI can reject JSON and still provide a plain report")
                let before = ContinuousClock.now
                try check(AntigravityCLI.fetch(using: delayed, timeout: 0.7) == nil &&
                          before.duration(to: .now) < .seconds(1.6), "All attempts must share one quota deadline")
            }
            try await LibraryChecks.network()
            try await LibraryChecks.networkRecovery()
            try await IPReputationChecks.recovery()
            try await VPSRouteProfileChecks.recovery()
            try CodexAppServerChecks.boundedWrites()
            try LibraryChecks.profileAccents()
            try LibraryChecks.apiEstimates()
            try await LibraryChecks.retainedUsage()
            try await LibraryChecks.history()
            try await LibraryChecks.messageSearchAndNotes()
            try await LibraryChecks.adapters()
            try LibraryChecks.codexSessionVisibility()
            try LibraryChecks.subagentFamilies()
            try LibraryChecks.projectMembershipAndRecents()
            try LibraryChecks.desktopObservation()
            try LibraryChecks.linkCandidates()
            try LibraryChecks.linksAndHistory()
            try AntigravityReportChecks.run()
            try LibraryChecks.mcpActivity()
            try LibraryChecks.hookReadiness()
            try await LibraryChecks.hookQueryRecovery()
            try LibraryChecks.mcpRegistration()
            try LibraryChecks.codexTranscriptKeyOrder()
            try TranscriptActivityChecks.run()
            try AntigravityActivityChecks.run()
            try LibraryChecks.codexQuotaRefresh()
            try LibraryChecks.projectConnectionTargets()
            try LibraryChecks.projectDisconnect()
            try LibraryChecks.agentTurnMonitor()
            try await LibraryChecks.localSmoke()
            print("Concertino checks passed.")
        } catch {
            FileHandle.standardError.write(Data("Concertino check failed: \(error)\n".utf8))
            exit(1)
        }
    }
}
#else
final class LibraryTests: XCTestCase {
    func testMessageSearchAndNotes() async throws { try await LibraryChecks.messageSearchAndNotes() }
    func testHistory() async throws { try await LibraryChecks.history() }
    func testRetainedUsage() async throws { try await LibraryChecks.retainedUsage() }
    func testAPIEstimates() throws { try LibraryChecks.apiEstimates() }
    func testNetwork() async throws { try await LibraryChecks.network() }
    func testNetworkRecovery() async throws { try await LibraryChecks.networkRecovery() }
    func testProfileAccents() throws { try LibraryChecks.profileAccents() }
    func testAdapters() async throws { try await LibraryChecks.adapters() }
    func testCodexSessionVisibility() throws { try LibraryChecks.codexSessionVisibility() }
    func testSubagentFamilies() throws { try LibraryChecks.subagentFamilies() }
    func testProjectMembershipAndRecents() throws { try LibraryChecks.projectMembershipAndRecents() }
    func testDesktopObservation() throws { try LibraryChecks.desktopObservation() }
    func testLinkCandidates() throws { try LibraryChecks.linkCandidates() }
    func testLinksAndHistory() throws { try LibraryChecks.linksAndHistory() }
    func testMCPActivity() throws { try LibraryChecks.mcpActivity() }
    func testHookQueryRecovery() async throws { try await LibraryChecks.hookQueryRecovery() }
    func testHookReadiness() throws { try LibraryChecks.hookReadiness() }
    func testMCPRegistration() throws { try LibraryChecks.mcpRegistration() }
    func testCodexTranscriptKeyOrder() throws { try LibraryChecks.codexTranscriptKeyOrder() }
    func testCodexQuotaRefresh() throws { try LibraryChecks.codexQuotaRefresh() }
    func testProjectConnectionTargets() throws { try LibraryChecks.projectConnectionTargets() }
    func testProjectDisconnect() throws { try LibraryChecks.projectDisconnect() }
    func testAgentTurnMonitor() throws { try LibraryChecks.agentTurnMonitor() }
}
#endif
