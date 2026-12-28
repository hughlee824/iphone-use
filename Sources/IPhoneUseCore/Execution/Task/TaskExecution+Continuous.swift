import Foundation

extension TaskExecution {
    func drive(_ controller: TaskController, on initial: TaskPage) throws {
        try validate(initial)
        if let checkpoint = controller.checkpoint { try restore(checkpoint, on: initial) }
        let inspectionOnly = controller.entry == .local && pending.isEmpty && planner == nil
            && controller.routeReady == nil && controller.proposed.isEmpty
        try controller.start?.verifyDestination(initial, inspectionOnly: inspectionOnly)
        try requireContext(controller.gate, on: initial)
        if let start = controller.start {
            controller.initialContext = ["origin": trace.first?["observation"] ?? initial.frame.observation,
                                         "destination": initial.frame.observation, "home": start.fromHome,
                                         "idleSearch": start.idleSearch, "titleChecked": start.scopeTitle != nil,
                                         "inspectionOnly": inspectionOnly, "keyboardVisible": initial.frame.hasKeys]
        }
        try resolveOpening(controller, on: initial)
        guard let opening = current else { throw Self.noFrame }
        // A cold recognizer or a planner can outlive the opening view. A
        // refresh replaces only the observation, never the launch or any input.
        // A pending inspection consumes the opening evidence without acting.
        // Review obtains a fresh frame before admitting any resulting action.
        let inspecting = controller.entry == .delegated && pending.isEmpty && planner is CodexTaskPlanner
        if !inspecting, opening.age > TaskPage.refreshInterval,
           controller.entry == .delegated || controller.start != nil && !pending.isEmpty {
            let updated = try refresh(opening)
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
            if pending.isEmpty || reason != nil || page.frame.visualReview == true {
                guard let next = try reconsider(page, after: reason, controller: controller) else { return }
                page = next
                reason = nil
                recoveredHere = false
                if pending.isEmpty, !controller.proposed.isEmpty { continue }
            }
            guard let step = nextStep(on: page, controller: controller) else { return }
            let source = page
            defer { source.reviewedNavigation = nil }
            do {
                try controller.record(step, on: page)
                let next = try advance(step, page: page, controller: controller)
                completed.append(["step": step.value, "observation": next.frame.observation])
                pending.removeFirst()
                page = next
                recoveredHere = false
            } catch let failure as IPhoneUseError {
                guard let fresh = current else { throw failure }
                if lastInputUnresolved {
                    try readOnlyReview(failure, on: fresh, controller: controller)
                    throw failure
                }
                let ownsRecovery = step.kind == .query || (controller.entry == .delegated &&
                    [.read, .find, .gallery, .navigate, .choose].contains(step.kind))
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
                recordObstacle(failure, step: step, on: fresh, controller: controller)
                reason = failure
                page = fresh
            }
        }
    }

    private func recordObstacle(_ failure: IPhoneUseError, step: TaskStep, on page: TaskPage,
                                controller: TaskController) {
        controller.stoppedAt = failure.code
        guard step.kind == .query, controller.issued.contains(step.text), failure.code != "task_repeat" else { return }
        completed.append(["step": step.value, "observation": page.frame.observation,
                          "status": "submitted_waiting_for_results"])
        pending.removeFirst()
    }

    private func nextStep(on page: TaskPage, controller: TaskController) -> TaskStep? {
        if completed.isEmpty && !lastInputUnresolved && controller.entry == .delegated {
            pending = page.scopedSteps(pending, criteria: controller.criteria)
        }
        return pending.first
    }

    static let canRefer: Set<String> = [
        "task_read_end", "task_target_missing", "task_gallery_missing", "task_search_unavailable",
        "task_ambiguous", "task_scroll_blocked", "task_unsafe", "task_query_changed", "task_search_pending",
        "task_search_scope", "task_repeat", "screen_changed", "target_region_changed", "stale_observation"
    ]

    private func reconsider(_ page: TaskPage, after reason: IPhoneUseError?,
                            controller: TaskController) throws -> TaskPage? {
        // A closing delegate can review confirmed reading evidence directly.
        // Active targets, missing evidence and handoff still require a real tree.
        let visualReview = controller.standalone && pending.isEmpty && reason == nil &&
            !lastInputUnresolved && page.frame.visual && !memory.truncated &&
            (controller.reading.last?["observations"] as? [String])?.last == page.frame.observation &&
            memory.pages.last?["observation"] as? String == page.frame.observation
        let choosing = page.frame.visualReview == true && !lastInputUnresolved && controller.standalone
        let updated = try visualReview || choosing ? page : full(page)
        try remember(updated, controller: controller)
        guard let planner else {
            if let reason { throw reason }
            return nil
        }
        let (reviewed, decision) = try reviewedDecision(planner, on: updated, reason: reason, controller: controller)
        var choice = decision
        let proposal = controller.proposed
        controller.proposed = []
        note = choice.note
        if choice.outcome == .blocked {
            throw reason ?? IPhoneUseError("task_handoff", "Review the remaining goal and current observation")
        }
        if choice.outcome == .proceed { choice = TaskDecision(steps: proposal, note: choice.note) }
        if choice.steps.isEmpty { return nil }
        if reviewed.frame.visualReview == true && choice.steps.count == 1 && choice.steps.first?.kind == .refresh {
            // An image update alone consumes no navigation or reading intent.
            pending = choice.steps + pending
        } else {
            pending = replacement(choice)
        }
        for step in choice.steps where step.kind == .query && !controller.originalQueries.contains(step.text) {
            controller.originalQueries.append(step.text)
        }
        guard let latest = current else { throw Self.noFrame }
        try validate(latest)
        latest.reviewedNavigation = TaskNavigationDecision(choice.steps.first, on: reviewed)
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
        let combined = choice.steps + choice.replace.retained(from: pending)
        guard controller?.entry == .delegated else { return combined }
        // Inserting a continuation before its pending query must not
        // enqueue the very same input a second time.
        var queries = Set<String>()
        return combined.filter { $0.kind != .query || queries.insert($0.text).inserted }
    }

    private func advance(_ step: TaskStep, page: TaskPage, controller: TaskController) throws -> TaskPage {
        if step.kind == .refresh, let decision = controller.decisionFrame,
           decision.observation != page.frame.observation { return page }
        if [.navigate, .choose, .select, .point].contains(step.kind) {
            var source = try full(page)
            if step.kind == .navigate {
                return try followRoute(step, on: source, controller: controller)
            } else if !source.delegated, step.kind == .choose && submitted != nil && source.frame.hasKeys {
                source = try refresh(source)
                guard !source.frame.hasKeys else {
                    throw IPhoneUseError("task_search_pending", "Inspect the current results without submitting again")
                }
            }
            try remember(source, controller: controller)
            let next = try execute(step, on: source)
            let resultSelection = step.kind == .choose ||
                ((step.kind == .select || step.kind == .point) && submitted.map(source.showsQuery) == true)
            if resultSelection, let gallery = controller.galleryAfterChoice {
                controller.galleryAfterChoice = nil
                if pending.count == 1, !lastInputUnresolved, next.hasGalleryToRead {
                    pending.append(gallery)
                }
            }
            return next
        }
        var result = try execute(step, on: page)
        if step.kind == .query {
            if !step.submit { submitted = step.text }
            controller.issued.insert(step.text)
            if controller.entry == .delegated {
                result = try searchLanding(step, from: page, on: result, controller: controller)
            }
            try remember(result, controller: controller, queryResult: result.delegated ? step.text : nil)
        }
        return result
    }

    /// Pass a visible target directly to navigation. No action or refresh
    /// can occur between resolution and use. A scroll starts a new lookup.
    private func followRoute(_ step: TaskStep, on page: TaskPage, controller: TaskController) throws -> TaskPage {
        if page.showsTitle(step.text) {
            try remember(page, controller: controller)
            return page
        }
        if let target = try page.target(step, allowVision: false) {
            try remember(page, controller: controller)
            return try navigate(step, on: page, resolved: target)
        }
        // Try the current image and let the thread resolve another name
        // before inventing a four-screen seek on a one-page list.
        if page.delegated, page.frame.singlePageList == true {
            try remember(page, controller: controller)
            return try navigate(step, on: page)
        }
        let find = try TaskStep(["op": "find", "text": step.text, "limit": 4])
        let result = try read(find, on: page)
        try remember(result, controller: controller)
        return try execute(step, on: result)
    }

    func remember(_ page: TaskPage, controller: TaskController, queryResult: String? = nil) throws {
        try validate(page)
        if let queryResult {
            let live = searchEvidence?.query == queryResult && searchEvidence?.live == true
            controller.preserveQuery(queryResult, on: page, live: live)
        }
        if page.frame.hasKeys { return }
        var image = page.availableVision
        if let last = memory.pages.last, last["observation"] as? String == page.frame.observation {
            // An already running recognizer can add evidence on the same view.
            let recorded = (last["sources"] as? [String])?.contains("ocr") == true
            if image == nil || (recorded && last["fastReading"] as? Bool != true) { return }
        } else if page.labels.isEmpty && image == nil && page.frame.visualReview != true {
            image = try? page.vision(wait: 0.6)
        }
        memory.collect(page, vision: image, terms: [])
        if queryResult == nil { controller.preserve(page) }
    }
}
