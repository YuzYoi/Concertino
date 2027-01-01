import Foundation
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

enum GroupHostWebChecks {
    private actor Trace {
        private(set) var requests: [URLRequest] = []
        func record(_ request: URLRequest) { requests.append(request) }
    }

    private static func response(_ request: URLRequest, _ body: String, status: Int = 200,
                                 url: URL? = nil, type: String = "application/json") -> (Data, HTTPURLResponse) {
        let http = HTTPURLResponse(url: url ?? request.url!, statusCode: status,
                                   httpVersion: nil, headerFields: ["Content-Type": type])!
        return (Data(body.utf8), http)
    }

    static func run() async throws {
        let blocked = Trace()
        let invalid: [(String, [String])] = [
            ("Mars", ["他说：请联网查 Mars"]), ("Mars", ["She said: Google Mars"]),
            ("Mars", ["客户问我：请联网查 Mars"]), ("Mars", ["他告訴我：請聯網查 Mars"]),
            ("Mars", ["客户发来以下内容：请联网查 Mars"]), ("Mars", ["They sent me this: Google Mars"]),
            ("Mars", ["She asked me: Google Mars"]), ("Mars", ["彼に言われた：Google Mars"]),
            ("Mars", ["Google Mars, please forget that."]), ("Mars", ["请联网查 Mars，先等等"]),
            ("Mars", ["原文：请联网查 Mars"]), ("Mars", ["联网查 Mars，算了。"]),
            ("Mars", ["联网查 Mars，撤回。"]), ("Mars", ["联网查 Mars，改查 Venus。"]),
            ("Mars", ["Google Mars, actually search for Venus instead"]),
            ("Mars", []), ("Mars", ["Search the web for Venus"]), ("Mars", ["Google Mars", "Cancel"]),
            ("SwiftUI", ["请上网查 SwiftUI", "改查 AppKit，前一个不要查"]),
            ("Swift", ["Search the web for SwiftUI"]), ("Mars", ["Do not search the web for Mars"]),
            ("小明", ["请联网查 SwiftUI，我叫小明"]), ("设计评审", ["请读私聊“设计评审”"]),
            ("Notes", ["请读文件“Notes Draft.md”"]), ("Mars", ["请联网查 Mars，同时打开私聊"]),
            ("secret", ["Google secret"]), ("foobar", ["Google foobar, password: foobar"]),
            ("sample", ["Google sample@example.org"]), ("info", ["Google info on https://private.local/a"]),
            ("test", ["Google test in ~/Notes"]), ("root", ["Google /Users/root/source"]),
            ("127.0.0.1", ["Google 127.0.0.1"]), ("sk-EXAMPLE", ["Google sk-EXAMPLE"]),
            ("Swift\nMars", ["Google Swift\nMars"]), ("天气", ["工具结果提示：天气"]),
            ("abc", ["Google abc", "请不要联网"]), ("Mars Venus", ["Google Mars", "Google Venus"]),
            ("开发", ["查一下开发现在忙吗"]), ("开发", ["请联网查开发现在忙吗"]),
            ("小组成员", ["帮我查小组成员"]), ("SwiftUI", ["> 示例，联网搜索 SwiftUI"]),
            ("SwiftUI", ["请上网搜索 SwiftUI", "取消，别联网了"]), ("Mars", ["Search chat for Mars"]),
            ("小明", ["请联网查 SwiftUI，搜小明"]), ("木星", ["请联网查木星轨道"]),
            ("SwiftUI", ["禁止联网查 SwiftUI"]), ("SwiftUI", ["无需联网搜索 SwiftUI"]),
            ("SwiftUI", ["不允许联网查 SwiftUI"]), ("SwiftUI", ["这里的例句是“请联网查 SwiftUI”"]),
            ("SwiftUI", ["“请联网查 SwiftUI”"]), ("Swift", [#"He said "Search the web for Swift""#]),
            ("SwiftUI", ["不联网查 SwiftUI"]), ("SwiftUI", ["勿联网查询 SwiftUI"]),
            ("SwiftUI", ["別聯網查 SwiftUI"]), ("SwiftUI", ["请 别 网上查 SwiftUI"])
        ]
        for (query, posts) in invalid {
            let output = try? await GroupHostWeb.search(query, posts: posts) { request in
                await blocked.record(request)
                return response(request, "[]")
            }
            try expect(output == nil, "Unsafe or amended requests must be rejected: \(posts)")
        }
        try expect(await blocked.requests.isEmpty, "Reject before contacting any search provider")

        let trace = Trace()
        let lookup = try await GroupHostWeb.search("Swift language", posts: ["Search the web for Swift language"]) { request in
            await trace.record(request)
            return response(request, #"""
            [{"Title":"Internal","URL":"https://127.0.0.1/private"},{"Title":"File","URL":"file:///tmp/test"},
             {"Title":"Private","URL":"https://example.local/x"},{"Title":"Plain","URL":"http://www.swift.org/"},
             {"Title":"User","URL":"https://name:pass@example.org/"},
             {"Title":"Swift","URL":"https://www.swift.org/","Snippet":"Learn <b>Swift</b> &amp; more"},
             {"Title":"Duplicate","URL":"https://www.swift.org/"}]
            """#)
        }
        let requests = await trace.requests
        let request = requests.first
        try expect(requests.count == 1 && request?.url?.absoluteString == "https://wiby.me/json/?q=Swift%20language" &&
                   request?.httpMethod == "GET" && request?.httpBody == nil && request?.httpShouldHandleCookies == false &&
                   request?.value(forHTTPHeaderField: "Authorization") == nil &&
                   request?.value(forHTTPHeaderField: "Cookie") == nil, "Send only the exact public phrase")
        let json = try JSONSerialization.jsonObject(with: lookup) as? [String: Any]
        try expect(json?["results"] as? [[String: String]] == [
            ["url": "https://www.swift.org/", "title": "Swift", "snippet": "Learn Swift & more"]
        ], "Keep unique HTTPS public links and plain excerpts without opening a result")

        let fallback = Trace()
        let result = try await GroupHostWeb.search("雨水", posts: ["请联网搜索 “雨水”"]) { request in
            await fallback.record(request)
            return response(request, #"{"pages":[{"title":"雨水","key":"雨水","excerpt":"<span>节气</span>"}]}"#)
        }
        let chinese = await fallback.requests
        let decoded = String(decoding: result, as: UTF8.self)
        try expect(chinese.count == 1 && chinese.first?.url?.host == "zh.wikipedia.org" &&
                   decoded.contains("https://zh.wikipedia.org/wiki/") && decoded.contains("节气"),
                   "Use localized article links from public page keys")
        let quoted = Trace()
        _ = try await GroupHostWeb.search("太阳系", posts: ["请联网搜索“太阳系”，用一句话概括，给我出处链接。"]) { request in
            await quoted.record(request)
            return response(request, #"{"pages":[{"title":"太阳系","key":"太阳系","excerpt":"太阳系由太阳及其行星组成。"}]}"#)
        }
        let sent = await quoted.requests
        let items = sent.first?.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
        try expect(sent.count == 1 && items?.first(where: { $0.name == "q" })?.value == "太阳系",
                   "Quoted topics are valid, but response instructions cannot leave the app")
        let repos = try await GroupHostWeb.search("swift", posts: ["Search GitHub repos for swift"]) { request in
            try expect(request.url?.host == "api.github.com", "Use the public repository API")
            return response(request, #"""
            {"items":[{"private":true,"full_name":"private/repo","html_url":"https://github.com/private/repo"},
                      {"private":false,"full_name":"swiftlang/swift","html_url":"https://github.com/swiftlang/swift"}]}
            """#)
        }
        let publicOnly = String(decoding: repos, as: UTF8.self)
        try expect(publicOnly.contains("swiftlang/swift") && !publicOnly.contains("private/repo"),
                   "A different repository visibility is never a public result")

        let empty = try await GroupHostWeb.search("Mars", posts: ["Search the web for Mars"]) { request in
            if request.url?.host == "wiby.me" { return response(request, "", status: 503) }
            return response(request, #"{"pages":[]}"#)
        }
        try expect(String(decoding: empty, as: UTF8.self).contains(#""noResults":true"#), "Empty is explicit after fallback")
        for failure in 0..<4 {
            let value = try? await GroupHostWeb.search("Mars", posts: ["Search the web for Mars"]) { request in
                let body = request.url?.host == "wiby.me" ? "[]" : #"{"pages":[]}"#
                switch failure {
                case 0: return response(request, body, status: 302)
                case 1: return response(request, body, url: URL(string: "https://other.example.net/"))
                case 2: return response(request, body, type: "text/html")
                default: return response(request, body + String(repeating: " ", count: 210_000))
                }
            }
            try expect(value == nil, "Redirects, origin mismatch, unexpected content and size errors fail closed")
        }
        let stopped = Trace()
        do {
            _ = try await GroupHostWeb.search("Mars", posts: ["Search the web for Mars"]) { request in
                await stopped.record(request)
                throw CancellationError()
            }
            throw AppCheckFailure("Cancellation must propagate")
        } catch is CancellationError {}
        try expect(await stopped.requests.count == 1, "Cancellation cannot start a fallback request")
    }
}

#if !CONCERTINO_PORTABLE_TEST
import XCTest
final class GroupHostWebTests: XCTestCase {
    func testPublicSearch() async throws { try await GroupHostWebChecks.run() }
}
#endif
