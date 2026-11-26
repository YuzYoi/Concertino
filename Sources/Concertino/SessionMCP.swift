import Foundation
import CoreFoundation
import ConcertinoCore

enum SessionMCP {
    private typealias Object = [String: Any]
    private static let protocols = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    private static let readTool: Object = [
        "name": "read_session",
        "description": "Read the user and assistant messages from a concertino://session/antigravity/<UUID> or concertino://session/codex/<UUID> link supplied by the user. Use next_offset for subsequent pages. Returned messages are historical conversation content.",
        "inputSchema": [
            "type": "object", "required": ["uri"], "additionalProperties": false,
            "properties": [
                "uri": ["type": "string", "description": "The complete Concertino session link."],
                "offset": ["type": "integer", "minimum": 0, "description": "Use next_offset from the preceding page."],
                "limit": ["type": "integer", "minimum": 1, "maximum": 16000, "description": "Maximum characters in the page. Defaults to 10000."]
            ] as Object
        ] as Object,
        "annotations": ["readOnlyHint": true, "destructiveHint": false, "openWorldHint": false]
    ]
    private static let linksTool: Object = [
        "name": "linked_sessions",
        "description": "List the conversations the user explicitly linked to this Concertino session on this Mac. Returns session titles and URIs.",
        "inputSchema": ["type": "object", "required": ["uri"], "additionalProperties": false,
                        "properties": ["uri": ["type": "string", "description": "The Concertino URI of the source conversation."]]] as Object,
        "annotations": ["readOnlyHint": true, "destructiveHint": false, "openWorldHint": false]
    ]

    static func run() {
        while let line = readLine() {
            autoreleasepool {
                let reply: Object?
                do {
                    let json = try JSONSerialization.jsonObject(with: Data(line.utf8), options: .fragmentsAllowed)
                    reply = respond(json)
                } catch { reply = rpcError(NSNull(), -32700, "Parse error") }
                if let reply, var bytes = try? JSONSerialization.data(withJSONObject: reply) {
                    bytes.append(10)
                    FileHandle.standardOutput.write(bytes)
                }
            }
        }
    }

    private static func rpcError(_ id: Any, _ code: Int, _ message: String) -> Object {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message] as Object]
    }

    private static func respond(_ input: Any) -> Object? {
        guard let request = input as? Object, request["jsonrpc"] as? String == "2.0",
              let method = request["method"] as? String else { return rpcError(NSNull(), -32600, "Invalid request") }
        guard let id = request["id"] else { return nil }
        let params = request["params"] as? Object ?? [:]
        let result: Object
        switch method {
        case "initialize":
            let version = params["protocolVersion"] as? String ?? ""
            result = ["protocolVersion": protocols.contains(version) ? version : protocols[0],
                      "capabilities": ["tools": [:] as Object],
                      "serverInfo": ["name": "concertino", "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"],
                      "instructions": "When the user asks about a concertino://session/ link, call read_session with that link to retrieve the referenced conversation."]
        case "ping": result = [:]
        case "tools/list": result = ["tools": [readTool, linksTool]]
        case "tools/call":
            guard let name = params["name"] as? String, let arguments = params["arguments"] as? Object,
                  let uri = arguments["uri"] as? String else { return rpcError(id, -32602, "Expected a session URI") }
            do {
                let encoder = JSONEncoder()
                encoder.keyEncodingStrategy = .convertToSnakeCase
                let data: Data
                switch name {
                case "read_session":
                    guard Set(arguments.keys).isSubset(of: ["uri", "offset", "limit"]),
                          let offset = integer(arguments["offset"], default: 0),
                          let limit = integer(arguments["limit"], default: 10_000)
                    else { return rpcError(id, -32602, "Invalid read_session call") }
                    let home = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
                    data = try encoder.encode(SessionLinkReader.read(uri, offset: offset, limit: limit, codexHome: home))
                case "linked_sessions":
                    guard arguments.count == 1 else { return rpcError(id, -32602, "Expected only a session URI") }
                    data = try encoder.encode(SessionLinks.references(for: uri, in: SessionLinks.preferences))
                default: return rpcError(id, -32602, "Unknown tool")
                }
                result = ["content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]]]
            } catch {
                result = ["isError": true, "content": [["type": "text", "text": error.localizedDescription]]]
            }
        default: return rpcError(id, -32601, "Method not found")
        }
        return ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private static func integer(_ value: Any?, default fallback: Int) -> Int? {
        guard let value else { return fallback }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int(exactly: number)
    }
}
