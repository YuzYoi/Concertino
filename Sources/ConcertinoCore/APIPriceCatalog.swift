import CryptoKit
import Foundation

/// Immutable for an entire scan. Catalogs contain data only, never URLs or code.
/// USD per million tokens. The initial, undated row preserves legacy estimates
/// where historical quotes are unavailable. Subsequent rows start at midnight UTC.
public struct APIPriceCatalog: Sendable {
    public static let limit = 256 * 1024

    struct Prices: Codable, Equatable, Sendable {
        let input, read, write, output: Double
        var valid: Bool {
            [input, read, write, output].allSatisfy { $0.isFinite && (0...100_000).contains($0) }
        }
    }

    struct Rate: Codable, Equatable, Sendable {
        struct Long: Codable, Equatable, Sendable {
            let above: Int
            let prices: Prices
        }
        let from: String?
        let standard: Prices
        let long: Long?
    }

    struct Model: Codable, Sendable {
        let name: String
        let aliases: [String]
        let rates: [Rate]
    }

    struct Document: Codable, Sendable {
        let schema, revision: Int
        let published: String
        let models: [Model]
    }

    struct Envelope: Codable {
        let catalog: Document
        let signature: String
    }

    struct Timeline: Sendable {
        let name: String
        let rows: [(start: Date, rate: Rate)]
        func rate(at date: Date) -> Rate? { rows.last { $0.start <= date }?.rate }
    }

    public struct Edition: Codable, Equatable, Sendable {
        public let revision: Int
        public let published: String
        public let fingerprint: String
    }

    public let edition: Edition
    private let index: [String: Timeline]

    // These aliases are exact. Preserve unknown variants (e.g. "preview") as
    // unpriced rather than guessing from a family name.
    func timeline(for model: String) -> Timeline? {
        var key = model.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = index[key] { return exact }
        if let effort = key.lastIndex(of: "("), effort > key.startIndex,
           key[key.index(before: effort)] == " ",
           ["(low)", "(medium)", "(high)", "(xhigh)", "(max)", "(minimal)"].contains(key[effort...]) {
            key = String(key[..<key.index(before: effort)])
        }
        for suffix in ["-low", "-medium", "-high", "-xhigh", "-max", "-minimal"] where key.hasSuffix(suffix) {
            key = String(key.dropLast(suffix.count))
            break
        }
        if key.hasSuffix("-tiered") { key = String(key.dropLast("-tiered".count)) }
        return index[key]
    }

    static func message(_ document: Document) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return Data("Concertino-API-Prices-v1\nYuzYoi/Concertino\n".utf8) + (try encoder.encode(document))
    }

    // The verifier receives the installed app's pinned public key separately.
    // Only the seed in the app bundle and the offline signer accept a plain document.
    public init?(signed data: Data, publicKey: String) {
        guard (1...Self.limit).contains(data.count),
              let raw = Data(base64Encoded: publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
              let file = try? JSONDecoder().decode(Envelope.self, from: data),
              let signature = Data(base64Encoded: file.signature),
              let message = try? Self.message(file.catalog),
              key.isValidSignature(signature, for: message) else { return nil }
        self.init(file.catalog)
    }

    init?(_ document: Document) {
        let dates = ISO8601DateFormatter()
        dates.formatOptions = [.withFullDate]
        dates.timeZone = TimeZone(secondsFromGMT: 0)
        func day(_ text: String) -> Date? {
            guard text.utf8.count == 10, let date = dates.date(from: text),
                  dates.string(from: date) == text else { return nil }
            return date
        }
        guard document.schema == 1, (1...999_999_999).contains(document.revision),
              day(document.published) != nil, (1...512).contains(document.models.count),
              let message = try? Self.message(document), message.count <= Self.limit else { return nil }
        var index: [String: Timeline] = [:]
        for model in document.models {
            guard (1...128).contains(model.rates.count), model.aliases.count <= 64 else { return nil }
            var rows: [(start: Date, rate: Rate)] = []
            for rate in model.rates {
                guard rate.standard.valid else { return nil }
                if let long = rate.long {
                    guard (1...1_000_000_000).contains(long.above), long.prices.valid else { return nil }
                }
                let start: Date
                if let from = rate.from {
                    guard let date = day(from), date > (rows.last?.start ?? .distantPast) else { return nil }
                    start = date
                } else {
                    guard rows.isEmpty else { return nil }
                    start = .distantPast
                }
                rows.append((start, rate))
            }
            let timeline = Timeline(name: model.name, rows: rows)
            for label in [model.name] + model.aliases {
                let key = label.lowercased()
                guard (1...96).contains(label.utf8.count), index[key] == nil,
                      label.utf8.allSatisfy({ (32...126).contains($0) }),
                      !label.hasPrefix(" "), !label.hasSuffix(" ") else { return nil }
                index[key] = timeline
            }
        }
        self.index = index
        edition = Edition(revision: document.revision, published: document.published,
                          fingerprint: Data(SHA256.hash(data: message)).base64EncodedString())
    }

    /// Every snapshot must stand alone for users who skipped revisions.
    /// Never drop or redirect an existing alias, or overwrite its old rates.
    public func supersedes(_ old: Self) -> Bool {
        guard edition.revision > old.edition.revision, edition.published >= old.edition.published else { return false }
        return old.index.allSatisfy { key, prior in
            guard let next = index[key], next.name == prior.name else { return false }
            return next.rows.starts(with: prior.rows, by: { $0.rate == $1.rate })
        }
    }

    private init() {
        index = [:]
        edition = Edition(revision: 0, published: "", fingerprint: "")
    }

    static func bundledDocument() -> Document? {
        // App packaging flattens resources. The SwiftPM library also works
        // independently and must never use the caller's working directory.
        let bundle: Bundle
        #if SWIFT_PACKAGE
        bundle = Bundle.main.bundleURL.pathExtension == "app" &&
            Bundle.main.bundleIdentifier == "io.github.idealstarry.concertino" ? .main : .module
        #else
        bundle = .main
        #endif
        guard let url = bundle.url(forResource: "api-prices", withExtension: "json"),
              let data = try? Data(contentsOf: url), data.count <= limit else { return nil }
        return try? JSONDecoder().decode(Document.self, from: data)
    }

    public static let bundled = bundledDocument().flatMap { APIPriceCatalog($0) } ?? APIPriceCatalog()
}
