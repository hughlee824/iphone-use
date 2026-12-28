import Foundation

/// Private to a standalone task on the serial session queue. A borrowed
/// session cannot acquire this right partway through its observation history.
final class TaskControlSession {
    private var owner: String?
    private var previous: (request: String, observation: String)?
    private var started = false
    private var consumed = false

    func admit(_ command: HostRequestExecution) throws {
        let request = command.request
        let key = request["taskControlOwner"] as? String
        let restoring = request["restoreTaskControl"] != nil
        let first = !started
        if command.operation != "status" { started = true }
        guard !consumed, let key, UUID(uuidString: key) != nil, request["includeTaskFrame"] as? Bool == true,
              command.config.backend == "apple-native" else {
            if command.operation != "status" { owner = nil; previous = nil }
            if restoring { throw NativeHIDRecovery.unavailable }
            return
        }
        if first, !restoring, command.operation == "observe", command.observations.entries.isEmpty {
            owner = key
        }
        if owner != key { owner = nil; previous = nil }
        if restoring {
            guard command.operation == "observe", owner == key, previous != nil else {
                throw NativeHIDRecovery.unavailable
            }
        } else {
            previous = nil
        }
    }

    /// Only the controller that opened this standalone session can opt
    /// a default navigation tap into the same live display path as a swipe.
    /// A receipt request on a borrowed session has no such authority.
    func ownsNavigation(_ command: HostRequestExecution, action: DeviceAction) -> Bool {
        guard !consumed, let owner, command.operation == "tap", action.kind == "tap",
              command.request["taskControlOwner"] as? String == owner,
              command.request["taskNavigationReceipt"] as? Bool == true,
              command.request["includeTaskFrame"] as? Bool == true, !command.touchPaste.pending,
              !action.explicitGlobalGuard, !action.explicitRegionGuard, action.protectedReferences.isEmpty,
              action.ignoredScreenRect == nil, action.dynamicRects == nil else { return false }
        return true
    }

    func noteLoss(_ command: HostRequestExecution) {
        guard !consumed, let owner, owner == command.request["taskControlOwner"] as? String,
              command.request["restoreTaskControl"] == nil, !command.touchPaste.pending,
              let backend = command.backend as? AppleDeviceBackend, backend.adaptiveExecution,
              backend.openTaskHID != nil, let current = command.observations.currentID,
              var facts = command.response["result"] as? TaskReply,
              let loss = TaskControlLoss(command.operation, reply: command.response, facts: facts),
              loss == .finishPaste || backend.pasteboard == nil || backend.pasteboard?.restored == true,
              loss.matches(current: current, source: command.action?.reference.observation,
                           facts: facts) else { return }
        if loss != .finishPaste { previous = (command.id, current) }
        facts["taskControlLoss"] = loss.rawValue
        facts["terminalEventAgeSeconds"] = backend.hid?.transport.diagnostics["terminalEventAgeSeconds"]
        command.response["result"] = facts
    }

    func restoreIfRequested(_ command: HostRequestExecution) throws -> TaskReply? {
        guard let requested = command.request["restoreTaskControl"] else { return nil }
        defer { previous = nil; consumed = true }
        guard let previous, requested as? String == previous.request, owner != nil,
              command.request["taskControlOwner"] as? String == owner, !command.touchPaste.pending,
              command.request["reference"] as? String == previous.observation,
              command.observations.currentID == previous.observation,
              let entry = command.observations.entries.last, entry.id == previous.observation,
              let native = command.backend as? AppleDeviceBackend else { throw NativeHIDRecovery.unavailable }
        // Invalidate before opening the channel. A failed replacement or
        // failed observation must not leave a reusable input reference.
        command.observations.invalidate("task_control_lost")
        var record = try native.recoverTaskHID(metadata: entry.capture.metadata)
        record["interruptedRequest"] = previous.request
        return record
    }
}
