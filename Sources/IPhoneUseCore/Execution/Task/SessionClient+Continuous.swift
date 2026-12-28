import Foundation

extension SessionClient {
    public static func continuous(entry: TaskEntry, session: String, reference: String, data: Data,
                                  evidence: URL? = nil, history: Bool = false,
                                  cancelled: @escaping () -> Bool = { false }) throws -> [String: Any] {
        let source = try ObservationReference(reference)
        guard source.node == nil, data.count <= 65_536, !cancelled() else { throw TaskPlan.invalid }
        let fields = try jsonObject(data)
        let controller = try TaskController(entry: entry, fields: fields) { ticket in
            let args = ["reference": source.observation, "taskTicket": ticket]
            let reply = try call(session: session, operation: "batch-inspect", fields: args)
            guard reply["ok"] as? Bool == true, let saved = reply["taskState"] as? TaskReply else {
                throw TaskCheckpoint.expired
            }
            return saved
        }
        controller.shareHistory = history && entry != .delegated
        return try execute(controller, reference: source.observation, evidence: evidence,
                           cancelled: cancelled) { session }
    }

    /// Validate the entire request before acquiring a device. The caller owns
    /// the new connection and can continue on the resulting observation.
    public static func startLocal(data: Data, evidence: URL?, history: Bool, cancelled: @escaping () -> Bool,
                                  connect: () throws -> String) throws -> [String: Any] {
        guard data.count <= 65_536, !cancelled() else { throw TaskPlan.invalid }
        var fields = try jsonObject(data)
        let checks = try TaskStart(removing: &fields)
        let controller = try TaskController(entry: .local, fields: fields)
        guard controller.plan.app != nil else { throw TaskPlan.invalid }
        controller.start = checks
        controller.shareHistory = history
        return try execute(controller, reference: nil, evidence: evidence,
                           cancelled: cancelled, connect: connect)
    }

    /// Overlap connection setup with the plan or, for image-dependent
    /// requests, planner startup. The CLI owns the new session through exit.
    public static func delegate(data: Data, evidence: URL?, cancelled: @escaping () -> Bool,
                                connect: () throws -> String) throws -> [String: Any] {
        guard data.count <= 65_536, !cancelled() else { throw TaskPlan.invalid }
        var fields = try jsonObject(data)
        let checks = fields["fromHome"] == nil ? nil : try TaskStart(removing: &fields)
        let controller = try TaskController(entry: .delegated, fields: fields)
        controller.standalone = true
        if checks != nil, controller.plan.app == nil { throw TaskPlan.invalid }
        controller.start = checks
        return try execute(controller, reference: nil, evidence: evidence,
                           cancelled: cancelled, connect: connect)
    }

    private static func execute(_ controller: TaskController, reference: String?,
                                evidence: URL?, cancelled: @escaping () -> Bool,
                                connect: () throws -> String) throws -> TaskReply {
        TaskRecognition.prewarm()
        let planner = controller.entry == .delegated
            ? try CodexTaskPlanner(options: controller.options, cancelled: cancelled) : nil
        if let planner, controller.needsOpeningImage {
            controller.preparing = PlannerJob(stop: planner.interrupt, prepare: planner.prepare)
        } else if let planner {
            controller.routeReady = PreparedRoute(planner: planner, plan: controller.plan,
                                                   bounds: controller.options["bounds"] as? String)
        }
        let session: String
        do {
            session = try connect()
        } catch {
            controller.finishPlanning()
            planner?.close()
            throw error
        }
        let owner = controller.standalone && controller.entry == .delegated ? UUID().uuidString : nil
        let run = TaskExecution(session: session, plan: controller.plan, evidence: evidence,
                                planner: planner, cancelled: cancelled) { operation, args in
            var fields = args
            fields["taskControlOwner"] = owner
            return try call(session: session, operation: operation, fields: fields)
        }
        run.controller = controller
        var result = run.run(reference: reference)
        if controller.shareHistory { result["earlierScreens"] = controller.images(for: result) }
        return result
    }
}
