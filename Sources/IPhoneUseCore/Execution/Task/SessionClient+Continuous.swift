import Foundation

extension SessionClient {
    public static func continuous(entry: TaskEntry, session: String, reference: String, data: Data,
                                  evidence: URL? = nil, history: Bool = false,
                                  cancelled: @escaping () -> Bool = { false }) throws -> [String: Any] {
        let source = try ObservationReference(reference)
        guard source.node == nil, data.count <= 65_536 else { throw TaskPlan.invalid }
        if cancelled() { throw TaskTiming.cancelled }
        let fields = try jsonObject(data)
        var resumed: TaskReply?
        let controller = try TaskController(entry: entry, fields: fields) { ticket in
            let args: TaskReply = ["reference": source.observation, "taskTicket": ticket,
                                   "includeTaskFrame": true, "includeObservation": true]
            let reply = try call(session: session, operation: "batch-inspect", fields: args)
            guard reply["ok"] as? Bool == true, let saved = reply["taskState"] as? TaskReply else {
                throw TaskCheckpoint.expired
            }
            // Older hosts return only the ticket state. Inspect those once, without consuming it again.
            if reply["taskFrame"] != nil, reply["result"] != nil { resumed = reply }
            return saved
        }
        controller.shareHistory = history && entry != .delegated
        return try execute(controller, reference: source.observation, evidence: evidence,
                           cancelled: cancelled, resumed: resumed) { session }
    }

    /// New sessions must outlive a quiet planning turn. An existing session
    /// retains the idle policy chosen by its owner.
    public typealias TaskSessionStarter = (IdleTimeout, @escaping () -> IPhoneUseError?) throws -> String

    /// Validate the entire request before acquiring a device. The caller owns
    /// the new connection and can continue on the resulting observation.
    public static func startLocal(data: Data, evidence: URL?, history: Bool, cancelled: @escaping () -> Bool,
                                  connect: () throws -> String) throws -> [String: Any] {
        try startLocal(data: data, evidence: evidence, history: history, cancelled: cancelled,
                       startSession: { _, _ in try connect() })
    }

    public static func startLocal(data: Data, evidence: URL?, history: Bool, cancelled: @escaping () -> Bool,
                                  startSession: TaskSessionStarter) throws -> [String: Any] {
        guard data.count <= 65_536 else { throw TaskPlan.invalid }
        if cancelled() { throw TaskTiming.cancelled }
        var fields = try jsonObject(data)
        let checks = try TaskStart(removing: &fields)
        let controller = try TaskController(entry: .local, fields: fields)
        guard controller.plan.app != nil else { throw TaskPlan.invalid }
        controller.start = checks
        controller.shareHistory = history
        return try launch(controller, evidence: evidence, cancelled: cancelled, startSession: startSession)
    }

    /// Overlap connection setup with the plan or, for image-dependent
    /// requests, planner startup. The CLI owns the new session through exit.
    public static func delegate(data: Data, evidence: URL?, cancelled: @escaping () -> Bool,
                                connect: () throws -> String) throws -> [String: Any] {
        try delegate(data: data, evidence: evidence, cancelled: cancelled, startSession: { _, _ in try connect() })
    }

    /// Pass the task clock into the Standard startup handshake. The caller
    /// still owns cleanup if a host was created before cancellation.
    public static func delegate(data: Data, evidence: URL?, cancelled: @escaping () -> Bool,
                                startSession: TaskSessionStarter) throws -> [String: Any] {
        guard data.count <= 65_536 else { throw TaskPlan.invalid }
        if cancelled() { throw TaskTiming.cancelled }
        var fields = try jsonObject(data)
        let checks = fields["fromHome"] == nil ? nil : try TaskStart(removing: &fields)
        let controller = try TaskController(entry: .delegated, fields: fields)
        controller.standalone = true
        if checks != nil, controller.plan.app == nil { throw TaskPlan.invalid }
        controller.start = checks
        return try launch(controller, evidence: evidence, cancelled: cancelled, startSession: startSession)
    }

    private static func launch(_ controller: TaskController, evidence: URL?, cancelled: @escaping () -> Bool,
                               startSession: TaskSessionStarter) throws -> TaskReply {
        try execute(controller, reference: nil, evidence: evidence, cancelled: cancelled) {
            try controller.plan.timing.connect(startSession, cancelled: cancelled)
        }
    }

    private static func execute(_ controller: TaskController, reference: String?,
                                evidence: URL?, cancelled: @escaping () -> Bool,
                                resumed: TaskReply? = nil, connect: () throws -> String) throws -> TaskReply {
        let timing = controller.plan.timing
        if let stop = timing.stopReason(cancelled) { throw stop }
        TaskRecognition.prewarm()
        let planner = controller.entry == .delegated
            ? try CodexTaskPlanner(options: controller.options, timing: timing, cancelled: cancelled) : nil
        if let planner, controller.needsOpeningImage {
            controller.preparing = PlannerJob(stop: planner.interrupt, prepare: planner.prepare)
        } else if let planner {
            controller.routeReady = PreparedRoute(planner: planner, plan: controller.plan,
                                                   bounds: controller.options["bounds"] as? String)
        }
        let session: String
        do {
            if let stop = timing.stopReason(cancelled) { throw stop }
            session = try connect()
        } catch {
            controller.finishPlanning()
            planner?.close()
            // Preserve any startup cleanup confirmation attached by the host.
            if let failure = error as? IPhoneUseError, !failure.diagnostics.isEmpty { throw failure }
            throw timing.stopReason(cancelled) ?? error
        }
        let owner = controller.standalone && controller.entry == .delegated ? UUID().uuidString : nil
        let run = TaskExecution(session: session, plan: controller.plan, evidence: evidence,
                                planner: planner, cancelled: cancelled) { operation, args in
            var fields = args
            fields["taskControlOwner"] = owner
            return try call(session: session, operation: operation, fields: fields)
        }
        run.controller = controller
        var result = run.run(reference: reference, resumed: resumed)
        if controller.shareHistory { result["earlierScreens"] = controller.images(for: result) }
        return result
    }
}
