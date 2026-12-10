import Foundation

public enum VPSHistoryFile {
    public typealias History = [String: [VPSSample]]

    private static func load(_ url: URL) throws -> (history: History, damaged: Data?) {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return ([:], nil) }
        let decoder = JSONDecoder()
        if let history = try? decoder.decode(History.self, from: data) { return (history, nil) }

        // One bad sample should not hide healthy runs, even within the same server.
        var recovered: History = [:]
        if let entries = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            for (id, value) in entries {
                guard let samples = value as? [Any] else { continue }
                recovered[id] = samples.compactMap { sample in
                    guard let object = sample as? [String: Any],
                          let bytes = try? JSONSerialization.data(withJSONObject: object) else { return nil }
                    return try? decoder.decode(VPSSample.self, from: bytes)
                }
            }
        }
        return (recovered, data)
    }

    public static func read(at url: URL) throws -> History {
        try load(url).history
    }

    public static func update(at url: URL, _ edit: (inout History) -> Bool) throws {
        let directory = url.deletingLastPathComponent()
        try SessionLinks.withLock(at: directory, wait: false) {
            var (history, damaged) = try load(url)
            guard edit(&history) else { return }
            let next = try JSONEncoder().encode(history)
            if let damaged {
                let backup = url.deletingPathExtension().appendingPathExtension("damaged-\(UUID().uuidString).json")
                try damaged.write(to: backup, options: .withoutOverwriting)
            }
            try next.write(to: url, options: .atomic)
        }
    }
}
