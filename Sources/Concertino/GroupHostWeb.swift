import Foundation

/// Only an exact topic from a current human post can leave the conversation.
/// Providers receive a search phrase, never a prompt, a path or another tool's output.
enum GroupHostWeb {
    private enum Failure: Error { case unavailable }
    private static let byteLimit = 196_608
    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    private struct Hit: Encodable {
        let title: String
        let url: String
        let snippet: String
    }

    private struct Page: Encodable {
        let source: String
        let results: [Hit]
        let noResults: Bool
    }

    nonisolated static func search(_ query: String, posts: [String]) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 6
        let session = URLSession(configuration: config, delegate: PublicOnly(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try await search(query, posts: posts) { request in
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.expectedContentLength <= byteLimit else { throw Failure.unavailable }
            var data = Data()
            for try await byte in bytes {
                guard data.count < byteLimit else { throw Failure.unavailable }
                data.append(byte)
            }
            return (data, http)
        }
    }

    // Do not follow result links, redirects or credential challenges.
    private final class PublicOnly: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let trust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
            completionHandler(trust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
        }
    }

    nonisolated static func search(_ query: String, posts: [String], fetch: Fetch) async throws -> Data {
        guard let post = authorizedPost(query, posts: posts) else { throw Failure.unavailable }
        let japanese = query.range(of: #"[\p{Hiragana}\p{Katakana}]"#, options: .regularExpression) != nil
        let chinese = query.range(of: #"\p{Han}"#, options: .regularExpression) != nil
        let wiki = Source.wikipedia(japanese ? "ja" : chinese ? "zh" : "en")
        let repositories = post.range(of: #"(?i)github|\b(?:repos?|repositories|repository)\b|开源|仓库|開源|倉庫|リポジトリ"#,
                                      options: .regularExpression) != nil
        let sources: [Source] = repositories ? [.github, wiki] : (chinese || japanese ? [wiki, .web] : [.web, wiki])
        var empty: Page?
        for source in sources {
            try Task.checkCancellation()
            let request = try source.request(query)
            do {
                let (data, http) = try await fetch(request)
                try Task.checkCancellation()
                guard data.count <= byteLimit, http.statusCode == 200, http.url == request.url,
                      http.mimeType == "application/json" else { continue }
                let hits = try source.results(data)
                let page = Page(source: source.name, results: hits, noResults: hits.isEmpty)
                if !hits.isEmpty { return try encode(page) }
                empty = page
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Keep network errors, which may quote the request URL, out of the transcript.
                try Task.checkCancellation()
            }
        }
        guard let empty else { throw Failure.unavailable }
        return try encode(empty)
    }

    private static func encode(_ page: Page) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        let data = try encoder.encode(page)
        guard data.count <= 16_384 else { throw Failure.unavailable }
        return data
    }

    private static func authorizedPost(_ query: String, posts: [String]) -> String? {
        guard let post = posts.last, post.utf8.count <= 1_024,
              !GroupHostIntent.isReported(post), !GroupHostIntent.isWithdrawn(post),
              (2...144).contains(query.utf8.count), (2...64).contains(query.count),
              query.split(separator: " ").count <= 8,
              query.range(of: #"\A[\p{L}0-9]+(?:[ -][\p{L}0-9]+)*\z"#, options: .regularExpression) != nil,
              query.rangeOfCharacter(from: .letters) != nil,
              query.range(of: #"(?i)[0-9]{5}|[0-9a-f]{12}|[a-z0-9]{25}|(?:sk|pk|ghp|xox[baprs])-"#,
                          options: .regularExpression) == nil else { return nil }
        // Older posts may have been superseded. Reject mixed private/public requests,
        // even when a substring (a folder, chat title or key fragment) looks harmless.
        let sensitive = [
            #"[/\\@~=%_><\x60\r\n]|[a-z0-9_-]\.[a-z0-9_-]|\d{6}|sk-|xox[baprs]-|AKIA[A-Z0-9]{12}"#,
            #"password|passwd|secret|cookie|bearer|authorization|credential|api[ -]?key|token\s*[:：]|localhost"#,
            #"密码|密碼|口令|验证码|驗證碼|令牌|密钥|金鑰|私钥|パスワード|認証コード"#,
            #"私聊|会话|會話|文件|群聊|聊天|群组|群組|成员|成員|私有|本地|账号|帳號|我叫|手机号|邮箱|住址"#,
            #"セッション|ファイル|ローカル|チャット|メンバー|アカウント"#,
            #"\b(?:private|internal|session|chat|file|local|account|member|cancel|stop|never|not|no|without|don't|don’t|example|quote)\b"#,
            #"禁止|无需|無需|无须|無須|不要|不用|不许|不允|不准|不必|不能|不想|不可|请勿|請勿|别搜|别查|别联网|別搜|別查|取消|示例|例句|举例|舉例|やめて|しない"#
        ]
        guard !sensitive.contains(where: { post.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil })
        else { return nil }
        // Require a human search instruction next to this phrase. An unrelated
        // word elsewhere in the same post does not authorize another lookup.
        let literal = NSRegularExpression.escapedPattern(for: query)
        guard let range = post.range(of: literal + #"(?![a-zA-Z0-9_-])"#, options: [.regularExpression, .backwards])
        else { return nil }
        let prefix = String(post[..<range.lowerBound])
        let suffix = String(post[range.upperBound...])
        guard !GroupHostIntent.isCorrection(suffix) else { return nil }
        let publicSource = #"(?i)\b(?:online|web|internet|google)\b|github|wikipedia|联网|聯網|网上|網上|上网|上網|网搜|網搜|网页|網頁|公开资料|公開資料|维基|維基|ウェブ|ネットで|ウィキペディア"#
        let lookup = #"(?i)(?:\b(?:search|look up|google|research)(?: (?:the|web|internet|online|github|repos?|wikipedia|for|about)){0,4}|查(?:找|询|詢|一下|一查|查)?|搜(?:索|一下|一搜|搜)?|检索|檢索|調べて|検索)(?:一下|有關|有关|关于|關於|公开资料|公開資料)?[\s:：]*\z"#
        let boundary = #"^(?:$|[\s，。！？、.,;?!'"’”」』》]|的|相关|相關|是什么|是什麼|について|を検索|を調べ)"#
        // Quotes may delimit a search topic but cannot authorize quoted instructions.
        let instruction = prefix.trimmingCharacters(in: CharacterSet(charactersIn: " "))
            .replacingOccurrences(of: #"['"‘“「『《]$"#, with: "", options: .regularExpression)
        let clause = prefix.split(whereSeparator: { "，。！？,;!?".contains($0) }).last.map(String.init) ?? ""
        guard instruction.rangeOfCharacter(from: CharacterSet(charactersIn: "'\"‘“「『《")) == nil,
              clause.rangeOfCharacter(from: CharacterSet(charactersIn: "不勿別别莫禁")) == nil,
              clause.range(of: publicSource, options: .regularExpression) != nil,
              suffix.range(of: boundary, options: .regularExpression) != nil,
              instruction.range(of: lookup, options: .regularExpression) != nil ||
                suffix.range(of: #"^\s*(?:を検索|を調べて|について調べて|を調べる)"#, options: .regularExpression) != nil
        else { return nil }
        return post
    }

    private enum Source {
        case web, wikipedia(String), github

        var name: String {
            switch self {
            case .web: "wiby.me"
            case .wikipedia(let language): "\(language).wikipedia.org"
            case .github: "api.github.com"
            }
        }

        func request(_ query: String) throws -> URLRequest {
            var parts = URLComponents()
            parts.scheme = "https"
            parts.host = name
            var items = [URLQueryItem(name: "q", value: query)]
            switch self {
            case .web: parts.path = "/json/"
            case .wikipedia:
                parts.path = "/w/rest.php/v1/search/page"
                items.append(.init(name: "limit", value: "5"))
            case .github:
                parts.path = "/search/repositories"
                items.append(.init(name: "per_page", value: "5"))
            }
            parts.queryItems = items
            guard let url = parts.url else { throw Failure.unavailable }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
            request.httpShouldHandleCookies = false
            request.setValue("Concertino (https://github.com/YuzYoi/Concertino)", forHTTPHeaderField: "User-Agent")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            return request
        }

        func results(_ data: Data) throws -> [Hit] {
            typealias Row = [String: Any]
            let json = try JSONSerialization.jsonObject(with: data)
            let rows: [Row]?
            switch self {
            case .web: rows = json as? [Row]
            case .wikipedia: rows = (json as? Row)?["pages"] as? [Row]
            case .github: rows = (json as? Row)?["items"] as? [Row]
            }
            guard let rows else { throw Failure.unavailable }
            var hits = [Hit]()
            for row in rows.prefix(20) {
                let title, url, snippet: String?
                switch self {
                case .web:
                    title = row["Title"] as? String
                    url = row["URL"] as? String
                    snippet = row["Snippet"] as? String ?? row["Description"] as? String
                case .wikipedia:
                    guard let key = row["key"] as? String, !key.isEmpty else { continue }
                    var parts = URLComponents()
                    parts.scheme = "https"
                    parts.host = name
                    parts.path = "/wiki/" + key
                    title = row["title"] as? String
                    url = parts.url?.absoluteString
                    snippet = row["excerpt"] as? String ?? row["description"] as? String
                case .github:
                    guard row["private"] as? Bool == false else { continue }
                    title = row["full_name"] as? String
                    url = row["html_url"] as? String
                    snippet = row["description"] as? String
                }
                guard let title, let url, publicLink(url), !hits.contains(where: { $0.url == url }) else { continue }
                let name = plain(title, limit: 128)
                guard !name.isEmpty else { continue }
                hits.append(Hit(title: name, url: url, snippet: plain(snippet ?? "", limit: 300)))
                if hits.count == 5 { break }
            }
            guard rows.isEmpty || !hits.isEmpty else { throw Failure.unavailable }
            return hits
        }
    }

    private static func publicLink(_ link: String) -> Bool {
        guard link.utf8.count <= 700, let url = URL(string: link, encodingInvalidCharacters: false),
              url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
              let host = url.host?.lowercased(), host.utf8.count <= 253,
              host.range(of: #"^(?:[a-z0-9-]{1,63}\.)+[a-z]{2,63}$"#, options: .regularExpression) != nil
        else { return false }
        return ![".local", ".localhost", ".internal", ".lan", ".home", ".arpa", ".invalid", ".onion", ".test"]
            .contains(where: host.hasSuffix)
    }

    private static func plain(_ html: String, limit: Int) -> String {
        let text = String(html.prefix(2_048))
            .replacingOccurrences(of: #"<[^>]{1,128}>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(text.prefix(limit))
    }
}
