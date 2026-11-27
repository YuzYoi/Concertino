import AppKit
import Darwin
import Foundation

public enum AntigravityDesktop {
    public static let source = "Antigravity.app"

    private struct Registration: Decodable {
        let pid: Int32
        let httpPort: Int
        let csrfToken: String
    }

    private struct Summary: Decodable {
        struct Response: Decodable { let groups: [Group] }
        struct Group: Decodable {
            let displayName: String
            let buckets: [Bucket]
        }
        struct Bucket: Decodable {
            let window: String?
            let remainingFraction: Double?
            let resetTime: String?
            let disabled: Bool?
        }
        let response: Response
    }

    public static func fetch() async -> [Quota]? {
        let servers = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.antigravity")
            .compactMap { $0.bundleURL?.appendingPathComponent("Contents/Resources/bin/language_server").resolvingSymlinksInPath() }
        guard !servers.isEmpty else { return nil }
        let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity/daemon")
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return nil }
        let registrations = files.filter { $0.lastPathComponent.range(of: #"^hub_[0-9]+\.json$"#, options: .regularExpression) != nil }
            .sorted { modified($0) > modified($1) }
        for file in registrations {
            guard let service = registration(at: file), isDesktopListener(service, servers: servers) else { continue }
            if let quotas = await query(service) { return quotas }
        }
        return nil
    }

    private static func modified(_ file: URL) -> Date {
        (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    private static func registration(at file: URL) -> Registration? {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0, (1...16384).contains(info.st_size),
              let data = try? handle.read(upToCount: 16385), data.count <= 16384,
              let record = try? JSONDecoder().decode(Registration.self, from: data),
              record.pid > 1, (1...65535).contains(record.httpPort), !record.csrfToken.isEmpty,
              !record.csrfToken.contains(where: { $0.isWhitespace || $0.isNewline }) else { return nil }
        return record
    }

    // The registration can outlive an app restart. Check the registered endpoint still belongs to this app.
    private static func isDesktopListener(_ service: Registration, servers: [URL]) -> Bool {
        var path = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(service.pid, &path, UInt32(path.count)) > 0,
              servers.contains(URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath()) else { return false }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-nP", "-a", "-p", String(service.pid), "-iTCP:\(service.httpPort)", "-sTCP:LISTEN", "-Fn"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        let lines = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n")
        process.waitUntilExit()
        return process.terminationStatus == 0 && lines.contains(Substring("n127.0.0.1:\(service.httpPort)"))
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func query(_ service: Registration) async -> [Quota]? {
        let url = URL(string: "http://127.0.0.1:\(service.httpPort)/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary")!
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
                                           "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0, "ExceptionsList": ["127.0.0.1"]]
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 6
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue(service.csrfToken, forHTTPHeaderField: "X-Codeium-Csrf-Token")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 262144 else { return nil }
        return readings(from: data, observed: Date())
    }

    static func readings(from data: Data, observed: Date) -> [Quota]? {
        guard let summary = try? JSONDecoder().decode(Summary.self, from: data) else { return nil }
        let fractional = ISO8601DateFormatter(), whole = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var readings: [Quota] = []
        for group in summary.response.groups where !group.displayName.isEmpty {
            for bucket in group.buckets {
                guard bucket.disabled != true, let remaining = bucket.remainingFraction, (0...1).contains(remaining) else { continue }
                let minutes: Int
                switch bucket.window {
                case "5h": minutes = 300
                case "weekly": minutes = 10080
                default: continue
                }
                let resets = bucket.resetTime.flatMap { fractional.date(from: $0) ?? whole.date(from: $0) }
                readings.append(Quota(minutes: minutes, usedPercent: (1 - remaining) * 100, resets: resets,
                                      observed: observed, group: group.displayName, source: source))
            }
        }
        return readings
    }
}
