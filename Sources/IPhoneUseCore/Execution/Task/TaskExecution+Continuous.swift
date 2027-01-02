import Foundation

extension TaskExecution {
    func drive(_ controller: TaskController, on initial: TaskPage) throws {
        try validate(initial)
        if let checkpoint = controller.checkpoint {
            try restore(checkpoint, on: initial)
            bindAddresses(count: pending.count, to: initial)
        }
        let inspectionOnly = controller.entry == .local && pending.isEmpty && planner == nil
            && controller.routeReady == nil && controller.proposed.isEmpty
        try controller.start?.verifyDestination(initial, inspectionOnly: inspectionOnly)
        try requireContext(controller.gate, on: initial)
        if let start = controller.start {
            controller.initialContext = ["origin": trace.first?["observation"] ?? initial.frame.observation,
                                         "destination": initial.frame.observation, "home": start.fromHome,
                                         "idleSearch": start.idleSearch, "titleChecked": start.scopeTitle != nil,
                                         "inspectionOnly": inspectionOnly, "keyboardVisible": initial.frame.hasKeys]
            if initial.frame.hasScreen() { controller.initialContext?["destinationEvidence"] = "screenshot" }
        }
        try resolveOpening(controller, on: initial)
        guard let opening = current else { throw Self.noFrame }
        // A cold recognizer or a planner can outlive the opening view. A
        // refresh replaces only the observation, never the launch or any input.
        // A pending inspection consumes the opening evidence without acting.
        // Review obtains a fresh frame before admitting any resulting action.
        let inspecting = controller.entry == .delegated && pending.isEmpty && planner is CodexTaskPlanner
        if !inspecting, opening.age > TaskPage.refreshInterval,
           controller.entry == .delegated || (!pending.isEmpty && pending.first?.kind != .refresh) {
            let updated = try refresh(opening, for: .decision)
            try verifyOpening(controller, on: updated)
            try follow(controller, initial: updated)
            return
        }
        if opening !== initial {
            try verifyOpening(controller, on: opening)
        } else if controller.entry == .delegated {
            try verifyCriteria(controller, on: initial)
        }
        try follow(controller, initial: opening)
    }

    private func follow(_ controller: TaskController, initial: TaskPage) throws {
        var page = initial
        var reason: IPhoneUseError?
        var recoveredHere = false
        while true {
            try check()
            // A borrowed picture supports a requested visual ranking.
            // It must not preempt an already addressed action in the queue.
            let reviewing = controller.browse.feedback != nil ||
                (page.frame.visualReview == true && pending.first?.requiresVisualChoice == true)
            if pending.isEmpty || reason != nil || reviewing {
                guard let next = try reconsider(page, after: reason, controller: controller) else { return }
                page = next
                reason = nil
                recoveredHere = false
                if pending.isEmpty, !controller.proposed.isEmpty { continue }
            }
            guard let step = pending.first else { return }
            let firstAction = trace.count
            do {
                page = try attempt(step, on: page) { try perform(step, on: page, controller: controller) }
                recoveredHere = false
            } catch let failure as IPhoneUseError {
                guard let fresh = current else { throw failure }
                if lastInputUnresolved {
                    try readOnlyReview(failure, on: fresh, controller: controller)
                    throw failure
                }
                let ownsRecovery = [.query, .read, .find, .locate, .gallery, .navigate, .choose].contains(step.kind)
                if !recoveredHere, !ownsRecovery, canRecover(failure, from: page) {
                    // No dispatch. Resolve against a new view, including a fresh
                    // check for the goal already being visible after a scroll.
                    page = fresh
                    recoveredHere = true
                    continue
                }
                // Local tickets have a fixed public contract. A delegate already
                // has a planner and a live view. Every interpretation failure
                // belongs to that thread, including newly added failure codes.
                guard controller.entry == .delegated || Self.canRefer.contains(failure.code) else { throw failure }
                recordObstacle(failure, step: step, on: fresh, since: firstAction, controller: controller)
                reason = failure
                page = fresh
            }
        }
    }

    private func perform(_ step: TaskStep, on page: TaskPage, controller: TaskController,
                         resolved: TaskTarget? = nil) throws -> TaskPage {
        let before = trace.count
        let next: TaskPage
        if step.kind == .query {
            if let choice = pending.dropFirst().first, choice.stateDetail {
                controller.navigation.see(page, lookingFor: choice.text)
            }
            let result = try query(step, on: full(page))
            if let destination = result.destination {
                // Only the choice ran. Do not claim a submission, attach a
                // query view or repeat the lookup after opening the target.
                pending.removeFirst()
                controller.bypassedLookups.insert(step.text)
                return try perform(destination.step, on: result.page, controller: controller,
                                   resolved: destination.target)
            }
            next = try afterQuery(step, from: page, on: result.page, controller: controller)
        } else {
            next = try advance(step, page: page, controller: controller, resolved: resolved)
        }
        // A scan paused for advice still owns its place in the plan.
        guard controller.browse.feedback == nil else { return next }
        completed.append(["step": step.value, "observation": next.frame.observation])
        pending.removeFirst()
        if step.kind == .query || step.kind == .gallery { controller.browse.reset() }
        guard [.navigate, .choose, .point, .select].contains(step.kind),
              let action = trace[before...].last(where: { $0["op"] as? String == "tap" }) else { return next }
        controller.browse.reset()
        if let source = action["sourceObservationID"] as? String {
            memory.items?.transition(step, from: source)
        }
        let updated = try afterNavigation(step, to: next, controller: controller)
        controller.leaveComposition(on: updated, pending: pending)
        if memory.items != nil { controller.preserve(updated, opening: true) }
        return updated
    }

    private func recordObstacle(_ failure: IPhoneUseError, step: TaskStep, on page: TaskPage,
                                since index: Int, controller: TaskController) {
        controller.stoppedAt = failure.code
        guard step.kind == .query,
              trace[index...].contains(where: { $0["progress"] as? String == "search_submitted" }) else { return }
        completed.append(["step": step.value, "observation": page.frame.observation,
                          "status": "submitted_waiting_for_results"])
        pending.removeFirst()
    }

    static let canRefer: Set<String> = [
        "task_read_end", "task_target_missing", "task_search_unavailable",
        "task_ambiguous",
        "task_search_scope", "screen_changed", "target_region_changed", "stale_observation"
    ]

    private func reconsider(_ page: TaskPage, after reason: IPhoneUseError?,
                            controller: TaskController) throws -> TaskPage? {
        // A closing delegate can review confirmed reading evidence directly.
        // Active targets, missing evidence and handoff still require a real tree.
        let visualReview = controller.standalone && pending.isEmpty && reason == nil &&
            !lastInputUnresolved && page.frame.visual && !memory.truncated &&
            (controller.reading.last?["observations"] as? [String])?.last == page.frame.observation &&
            memory.pages.last?["observation"] as? String == page.frame.observation
        let arrived = page.bodyUpdated && page.frame.visual && reason == nil && pending.isEmpty
        let choosing = (page.frame.visualReview == true || arrived) && !lastInputUnresolved && controller.standalone
        let updated = try visualReview || choosing ? page : full(page)
        try remember(updated, controller: controller)
        guard let planner else {
            if let reason { throw reason }
            return nil
        }
        let (reviewed, decision) = try reviewedDecision(planner, on: updated, reason: reason, controller: controller)
        controller.browse.reviewed()
        var choice = decision
        let proposal = controller.proposed
        controller.proposed = []
        note = choice.note
        if choice.outcome == .blocked {
            throw reason ?? IPhoneUseError("task_handoff", "Review the remaining goal and current observation")
        }
        if choice.outcome == .proceed { choice = TaskDecision(steps: proposal, note: choice.note) }
        if choice.steps.isEmpty { return nil }
        if pending.isEmpty, !controller.afterSelection.isEmpty,
           choice.replace != .insert || choice.steps.contains(where: { $0.kind != .refresh }) {
            pending = controller.afterSelection
            controller.afterSelection = []
        }
        if choice.replace == .all { controller.afterSelection = [] }
        pending = replacement(choice)
        bindAddresses(count: choice.steps.count, to: reviewed)
        for step in choice.steps where step.kind == .query && !controller.originalQueries.contains(step.text) {
            controller.originalQueries.append(step.text)
        }
        guard let latest = current else { throw Self.noFrame }
        try validate(latest)
        let firstReview = controller.entry == .delegated && completed.isEmpty && reason == nil
        if !proposal.isEmpty || firstReview, latest !== reviewed {
            // Keep caller-specified starting conditions. A planner hint
            // that prompted this inspection cannot put the same route on
            // hold again after the thread has already resolved it.
            try controller.start?.verifyDestination(latest)
            try requireContext(controller.gate, on: latest)
        }
        return latest
    }

    func bindAddresses(count: Int, to source: TaskPage) {
        for index in 0..<count {
            switch pending[index].kind {
            case .point: pending[index].pointSource = source
            case .select: pending[index].selectedFrom = source.frame
            default: break
            }
        }
    }

    // An unchanged document can still contain the answer. Only a read-only
    // review is permitted. Do not turn uncertain input into a confirmed result.
    private func readOnlyReview(_ failure: IPhoneUseError, on page: TaskPage,
                                controller: TaskController) throws {
        guard let planner, controller.entry == .delegated,
              lastFacts["pasteboard"] == nil,
              trace.last(where: { $0["op"] as? String != "observe" })?["op"] as? String != "text-finish"
        else { return }
        controller.stoppedAt = failure.code
        let updated = try full(page)
        try remember(updated, controller: controller)
        let choice = try consult(planner, page: updated, reason: failure.description, reviewOnly: true)
        if choice.steps.isEmpty { note = choice.note }
    }

    func requireContext(_ terms: [String], on page: TaskPage) throws {
        for term in terms where !page.labels.contains(where: { TaskString.contains($0.text, term) }) {
            guard try page.vision().lines.contains(where: { TaskString.contains($0.text, term) }) else {
                throw IPhoneUseError("task_initial_context", "Confirm the required account, page and scope")
            }
        }
    }

    func replacement(_ choice: TaskDecision) -> [TaskStep] {
        choice.steps + choice.replace.retained(from: pending)
    }

    private func advance(_ step: TaskStep, page: TaskPage, controller: TaskController,
                         resolved: TaskTarget?) throws -> TaskPage {
        if [.navigate, .choose, .select, .point].contains(step.kind) {
            let source = try full(page)
            if step.kind == .navigate {
                return try followRoute(step, on: source, controller: controller)
            }
            try remember(source, controller: controller, requestText: step.kind != .point,
                         reviewed: step.pointSource)
            if step.stateDetail, resolved == nil {
                let live = try detailPage(step, on: source, controller: controller)
                let row = live.stateDestination(step.text)?.row
                let target = try row.flatMap { try live.nativeTarget([$0], step: step) }
                return try navigate(step, on: live, resolved: target)
            }
            return try resolved.map { try navigate(step, on: source, resolved: $0) } ?? execute(step, on: source)
        }
        return try execute(step, on: page)
    }

    private func afterQuery(_ step: TaskStep, from page: TaskPage, on receipt: TaskPage,
                            controller: TaskController) throws -> TaskPage {
        if !step.submit { submitted = step.text }
        controller.issued.insert(step.text)
        memory.items?.transition(step, from: page.frame.observation)
        var result = receipt
        if controller.entry == .delegated {
            result = try searchLanding(step, from: page, on: result, controller: controller)
        }
        try remember(result, controller: controller, queryResult: result.delegated ? step.text : nil)
        return result
    }

    /// Pass a visible target directly to navigation. No action or refresh
    /// can occur between resolution and use. A scroll starts a new lookup.
    private func followRoute(_ step: TaskStep, on page: TaskPage, controller: TaskController) throws -> TaskPage {
        if let target = try page.searchTarget(named: step.text) {
            try remember(page, controller: controller)
            return try navigate(step, on: page, resolved: target)
        }
        // A search prefix describes an entry point, not a row to seek
        // through the feed. Try the current view, then let the caller decide.
        let search = pending.dropFirst().first?.kind == .query && TaskTarget.namesSearch(step.text)
        if search || page.frame.singlePageList == true {
            try remember(page, controller: controller)
            return try navigate(step, on: page)
        }
        if let target = try page.target(step, allowVision: false) {
            try remember(page, controller: controller)
            return try navigate(step, on: page, resolved: target)
        }
        let find = try TaskStep(["op": "find", "text": step.text, "limit": 4])
        let result = try read(find, on: page)
        if controller.browse.feedback != nil { return result }
        try remember(result, controller: controller)
        return try execute(step, on: result)
    }

    func remember(_ page: TaskPage, controller: TaskController, queryResult: String? = nil,
                  requestText: Bool = true, reviewed: TaskPage? = nil) throws {
        try validate(page)
        if let queryResult {
            let live = searchEvidence?.query == queryResult && searchEvidence?.live == true
            controller.preserveQuery(queryResult, on: page, live: live)
        }
        let keyboard = page.frame.hasKeys
        if keyboard && (queryResult == nil || page.frame.textRows == nil) { return }
        var image = page.availableVision
        if let last = memory.pages.last, last["observation"] as? String == page.frame.observation {
            // An already running recognizer can add evidence on the same view.
            let recorded = (last["sources"] as? [String])?.contains("ocr") == true
            if image == nil || (recorded && last["fastReading"] as? Bool != true) { return }
        } else if requestText && (page.labels.isEmpty || page.needsBodyText),
                  image?.textAvailable != true && page.frame.visualReview != true {
            image = try? page.vision(wait: 0.6)
        }
        memory.collect(page, vision: image, terms: [], rowsOnly: keyboard)
        if let reviewed, controller.standalone, controller.deliveredImages.contains(reviewed.frame.observation),
           TaskReviewMemory.redundantPicture(page, after: reviewed) { return }
        if queryResult == nil { controller.preserve(page) }
    }
}
