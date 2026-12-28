import Foundation

/// Open an empty, ephemeral thread in parallel with enumerating the disabled
/// tools. This handshake has no task data. A single reader joins both replies
/// before the planner can send any user text, observation or turn.
struct CodexStartup {
    let id: String
    let isolated: TimeInterval
    let created: TimeInterval

    init(parameters: TaskReply, send: (String, TaskReply) throws -> Int,
         receive: () throws -> TaskReply) throws {
        let thread = try send("thread/start", parameters)
        var tools = try send("mcpServerStatus/list", [:])
        var pages = 0
        var started: (String, TimeInterval)?
        var checked: TimeInterval?
        while started == nil || checked == nil {
            let event = try receive()
            guard let raw = event["id"] else { continue }
            guard event["method"] == nil, !isJSONBool(raw), let response = raw as? Int,
                  let result = event["result"] as? TaskReply else { throw CodexPipe.unavailable }
            if response == thread, started == nil {
                guard result["modelProvider"] as? String == "openai", let data = result["thread"] as? TaskReply,
                      data["ephemeral"] as? Bool == true, let name = data["id"] as? String, !name.isEmpty,
                      (result["sandbox"] as? TaskReply)?["type"] as? String == "readOnly"
                else { throw CodexPipe.unavailable }
                started = (name, CodexPipe.now)
            } else if response == tools, checked == nil {
                guard let rows = result["data"] as? [TaskReply],
                      rows.allSatisfy({ ($0["tools"] as? TaskReply)?.isEmpty == true })
                else { throw CodexPipe.unavailable }
                pages += 1
                if let next = result["nextCursor"] as? String {
                    guard pages < 20 else { throw CodexPipe.unavailable }
                    tools = try send("mcpServerStatus/list", ["cursor": next])
                } else {
                    checked = CodexPipe.now
                }
            } else {
                throw CodexPipe.unavailable
            }
        }
        guard let started, let checked else { throw CodexPipe.unavailable }
        id = started.0
        isolated = checked
        created = started.1
    }
}
