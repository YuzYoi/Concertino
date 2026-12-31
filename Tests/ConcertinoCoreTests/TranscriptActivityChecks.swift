import Foundation
#if !CONCERTINO_PORTABLE_TEST
import XCTest
@testable import ConcertinoCore
#endif

enum TranscriptActivityChecks {
    private struct Failure: Error { let reason: String }

    static func run() throws {
        let uuid = UUID().uuidString.lowercased()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("rollout-\(uuid).jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        let session = Session(agent: .codex, uuid: uuid, title: "Fixture", roots: [], created: nil,
                              updated: Date(), archived: false, isChild: false, isSideChat: false,
                              projectID: nil, sourceFile: file)
        let large = String(repeating: "x", count: 10_000)
        let log = [
            #"{"type":"session_meta","payload":{"id":"\#(uuid)"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"a"}}"#,
            #"{"type":"turn_context","payload":{"turn_id":"a","model":"example-a","effort":"medium"}}"#,
            #"{"type":"event_msg","payload":{"type":"user_message","message":"Question"}}"#,
            #"{"type":"response_item","payload":{"type":"reasoning","encrypted_content":"\#(large)"}}"#,
            #"{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"Reasoning","id":"r","durationMs":2200,"raw_content":"hidden"}}}"#,
            #"{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"Reasoning","id":"r","durationMs":2200}}}"#,
            #"{"type":"response_item","payload":{"type":"function_call","call_id":"f","name":"exec_command"}}"#,
            #"{"type":"response_item","payload":{"type":"function_call_output","call_id":"f","output":"\#(large)"}}"#,
            #"{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"CommandExecution","id":"f","status":"completed","parsed_cmd":[{"type":"read"},{"type":"search"},{"type":"list_files"}],"aggregated_output":"\#(large)"}}}"#,
            #"{"type":"event_msg","payload":{"type":"exec_command_end","call_id":"f"}}"#,
            #"{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"commandExecution","id":"failed","status":"failed","commandActions":[{"type":"unknown"}]}}}"#,
            #"{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"CommandExecution","id":"denied","status":"Declined"}}}"#,
            #"{"type":"event_msg","payload":{"type":"item_completed","turn_id":"unrelated","item":{"type":"CommandExecution","id":"wrong"}}}"#,
            #"{"type":"response_item","payload":{"type":"function_call","call_id":"n","name":"read_file"}}"#,
            #"{"type":"response_item","payload":{"type":"function_call_output","call_id":"n","output":"user rejected the request"}}"#,
            #"{"type":"event_msg","payload":{"type":"agent_message","message":"**First**"}}"#,
            #"{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"**First**"},{"type":"output_image","image_url":"https://example.invalid/x"},{"type":"output_image","image_url":"data:image/png;base64,AQID"}]}}"#,
            #"{"type":"event_msg","payload":{"type":"task_complete","turn_id":"a"}}"#,
            #"{"type":"event_msg","payload":{"type":"user_message","message":"Next"}}"#,
            #"{"payload":{"turn_id":"b","model":"example-a","effort":"medium"},"type":"turn_context"}"#,
            #"{"type":"compacted","payload":{"replacement_history":[{"type":"message","role":"user","content":"\#(large)"}]}}"#,
            #"{"type":"event_msg","payload":{"type":"context_compacted"}}"#,
            #"{"type":"event_msg","payload":{"type":"agent_message","message":"Second","images":["data:image/png;base64,BAU="]}}"#,
            #"{"type":"event_msg","payload":{"type":"agent_message","message":"Same settings"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"c"}}"#,
            #"{"type":"turn_context","payload":{"turn_id":"c","model":"example-a","reasoning_effort":"high"}}"#,
            #"{"type":"event_msg","payload":{"type":"agent_message","message":"Changed"}}"#,
            #"{"type":"event_msg","payload":{"type":"turn_aborted","turn_id":"c"}}"#,
            #"{"type":"response_item","payload":{"type":"function_call_output","output":{"type":"compacted","note":"\#(large)"}}}"#,
            #"{"type":"event_msg","payload":{"type":"agent_message","message":"Unknown"}}"#,
            #"{"type":"response_item","payload":{"type":"function_call","name":"list_dir","call_id":"outstanding"}}"#,
            #"{"type":"response_item","payload":{"type":"function_call","name":"read_file","call_id":"finished"}}"#,
            #"{"type":"response_item","payload":{"type":"function_call_output","call_id":"finished","output":"hidden"}}"#
        ]
        try (log.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        let plain = try TranscriptSnapshot.load(session)
        let reader = try TranscriptSnapshot.load(session, cached: plain, includeActivity: true)
        let again = try TranscriptSnapshot.load(session, cached: reader, includeActivity: true)
        let back = try TranscriptSnapshot.load(session, cached: reader)
        let search = try CodexSource.transcript(in: session, turn: nil, answer: nil, forSearch: true)
        let expected = ["Question", "**First**", "Next", "Second", "Same settings", "Changed", "Unknown"]
        guard plain.activity == nil, back.activity == nil, let activity = reader.activity,
              reader.isSameRevision(as: again), !reader.isSameRevision(as: plain),
              reader.byteCost > plain.byteCost, reader.replySettings == plain.replySettings,
              [plain.messages, reader.messages, back.messages, search.messages].allSatisfy({
                  $0.map(\.text) == expected && $0.map(\.id) == Array(expected.indices)
              }) else { throw Failure(reason: "Reader events leaked into user-visible text, search, or the ordinary cache") }
        let messages = reader.messages[...]
        guard let first = activity.step(before: 1, in: messages), first.thought,
              first.thoughtMilliseconds == 2200, first.model?.model == "example-a", first.model?.effort == "medium",
              !first.compacted, first.files == 1, first.searches == 1, first.listings == 1, first.commands == 1,
              first.pictures.count == 1, let image = first.pictures.first, image.imageData() == Data([1,2,3])
        else { throw Failure(reason: "Model, command classification, duplicate events, or paired assistant image") }
        guard let second = activity.step(before: 3, in: messages), second.compacted, second.model == nil,
              second.pictures.first?.imageData() == Data([4,5]), activity.step(before: 4, in: messages) == nil,
              activity.step(before: 4, in: messages[4...])?.model?.model == "example-a",
              activity.step(before: 5, in: messages)?.model?.effort == "high",
              activity.step(before: 6, in: messages) == nil, activity.step(before: 1, in: messages[2...]) == nil,
              activity.trailing.files == 1, activity.trailing.listings == 0, !activity.trailing.compacted
        else { throw Failure(reason: "Stale turn, model visibility, unconfirmed action, or compaction boundary") }
        try Data("changed".utf8).write(to: file)
        guard image.imageData() == nil else { throw Failure(reason: "An offset in a replaced log was reused") }
        try checkBoundaries(session)
    }

    private static func checkBoundaries(_ session: Session) throws {
        let photo = #"{"type":"event_msg","payload":{"type":"agent_message","message":"","images":["data:image/png;base64,AQID"]}}"#
        let shortLog = [
            #"{"type":"turn_context","payload":{"turn_id":"a","model":"old"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"a"}}"#,
            #"{"type":"event_msg","payload":{"type":"exec_command_end","call_id":"f","parsed_cmd":[{"type":"read"}]}}"#,
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"a"}}"#,
            #"{"type":"event_msg","payload":{"type":"exec_command_end","call_id":"f","parsed_cmd":[{"type":"read"}]}}"#,
            #"{"type":"event_msg","payload":{"type":"agent_message","message":"First"}}"#,
            #"{"type":"event_msg","payload":{"type":"turn_aborted","turn_id":"a"}}"#,
            #"{"type":"event_msg","payload":{"type":"exec_command_end","turn_id":"a","call_id":"late"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"b"}}"#,
            #"{"type":"event_msg","payload":{"type":"user_message","message":"Next"}}"#,
            #"{"type":"turn_context","payload":{"turn_id":"a","model":"stale"}}"#,
            #"{"type":"event_msg","payload":{"type":"agent_message","turn_id":"a","message":"","images":["data:image/png;base64,BAU="]}}"#,
            #"{"type":"response_item","payload":{"type":"function_call","name":"read_file","call_id":"x"}}"#,
            #"{"type":"response_item","payload":{"type":"function_call_output","call_id":"x","turn_id":"other","output":"done"}}"#,
            #"{"type":"event_msg","payload":{"type":"exec_command_end","call_id":"f","exit_code":1,"parsed_cmd":[{"type":"read"}]}}"#,
            #"{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"CommandExecution","id":"g","status":"failed","parsed_cmd":[{"type":"read"}]}}}"#,
            photo,
            #"{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_image","image_url":"data:image/png;base64,AQID"}]}}"#,
            #"{"type":"event_msg","payload":{"type":"agent_message","message":"Second","turn_id":"b"}}"#
        ] + Array(repeating: photo, count: 33)
        try (shortLog.joined(separator: "\n") + "\n").write(to: session.sourceFile, atomically: true, encoding: .utf8)
        let snapshot = try TranscriptSnapshot.load(session, includeActivity: true)
        guard let activity = snapshot.activity, snapshot.messages.map(\.text) == ["First", "Next", "Second"],
              activity.before[0]?.model?.model == "old", activity.before[0]?.files == 1, activity.before[1] == nil,
              let step = activity.before[2], step.model == nil, step.files == 0, step.commands == 2,
              step.pictures.count == 1, activity.trailing.pictures.count == 32
        else { throw Failure(reason: "A different turn, failed command or echoed image contaminated the activity") }
    }
}

#if !CONCERTINO_PORTABLE_TEST
final class TranscriptActivityTests: XCTestCase {
    func testReaderEvents() throws { try TranscriptActivityChecks.run() }
}
#endif
