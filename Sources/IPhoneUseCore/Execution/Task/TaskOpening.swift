import Foundation

/// Freeze the opening evidence on the executor queue. Only this immutable
/// input, never a live TaskPage or a phone handle, crosses to the planner.
struct TaskOpening {
    let observation: String
    let png: Data
    let text: String

    init(_ page: TaskPage) throws {
        observation = page.frame.observation
        png = try page.png()
        text = page.planningText
    }
}

extension TaskPage {
    /// A live, uniquely bound heading button is usable even if OCR split
    /// its caption. A substring in a list or a message isn't a heading.
    func namedHeading(_ name: String, menu: Bool = false) -> Bool {
        guard !frame.visual, delegated || !frame.partial, !frame.interrupted else { return false }
        let maxY = frame.bounds.height * (menu ? 0.30 : 0.16)
        let matches = frame.elements.filter { item in
            !item.disabled && !item.changesState && !item.isEditor && (delegated || item.identity != nil)
                && item.box.midY > 20 && item.box.midY < maxY && item.box.height < frame.bounds.height * 0.115
                && abs(item.center.x - frame.bounds.midX) < frame.bounds.width * 0.21
                && ["button", "text", "heading", "static_text"].contains(item.role)
                && TaskString.key(item.label) == TaskString.key(name)
        }
        guard let item = matches.first(where: { menu || $0.role == "button" || $0.role == "heading" })
        else { return false }
        if delegated { return true }
        // A title may also be exposed as the label inside the title button.
        // Only its location matters here. The menu resolves its own button.
        return matches.allSatisfy {
            ($0.ref != item.ref || $0.identity == item.identity) && $0.rect.matches(item.rect)
        }
    }

    var planningText: String {
        let compact = result["text"] as? String ?? ""
        return String((compact.components(separatedBy: "\nscreenshot=").first ?? "").prefix(24_000))
    }
}

extension TaskExecution {
    func resolveOpening(_ controller: TaskController, on page: TaskPage) throws {
        let bounds = controller.options["bounds"] as? String
        var opening: TaskOpening?
        if let preparing = controller.preparing, let planner = planner as? CodexTaskPlanner {
            let evidence = try TaskOpening(page)
            opening = evidence
            controller.delivered.insert(evidence.observation)
            controller.deliveredImages.insert(evidence.observation)
            _ = controller.history.rememberImage(evidence.observation, digest: page.frame.digest)
            let request = plan
            let output = PlannerOutput()
            controller.routeReady = PreparedRoute(stop: planner.interrupt, output: output) {
                try preparing.take()
                return try planner.route(request, bounds: bounds, opening: evidence, output: output)
            }
            controller.preparing = nil
        }
        guard let route = controller.routeReady else { return }
        decisions += 1
        let resolved = try controller.intent(route, overlap: { [self] in
            // Spend only the read already required for a stale opening.
            // Stay on the device queue, do not inspect or execute deltas.
            guard controller.standalone, controller.entry == .delegated, !controller.needsOpeningImage,
                  current === page, page.age > TaskPage.refreshInterval, !lastInputUnresolved else { return }
            let updated = try refresh(page, for: .decision)
            updated.prefetch()
            controller.initialContext?["refreshDuringIntent"] = updated.frame.observation
        }, repair: {
            guard let planner = self.planner as? CodexTaskPlanner else { throw TaskPlan.invalid }
            try self.check()
            self.decisions += 1
            let request = self.plan
            let output = PlannerOutput()
            return PreparedRoute(stop: planner.interrupt, output: output) {
                try planner.route(request, bounds: bounds, correcting: true, opening: opening, output: output)
            }
        })
        controller.routeReady = nil
        var steps = try resolved.compile()
        if resolved.criteria.kind == .images, resolved.target == nil, !resolved.queries.isEmpty,
           steps.last?.kind == .gallery {
            // The first group is speculative. Let the planner inspect that
            // evidence before taking a longer series of horizontal gestures.
            var gallery = steps.removeLast().value
            gallery["limit"] = min(resolved.limit, 2)
            controller.galleryAfterChoice = try TaskStep(gallery, continuous: true)
        }
        controller.criteria = resolved.criteria
        controller.originalQueries = resolved.queries
        controller.proposed = resolved.inspectFirst ? steps : []
        pending = resolved.inspectFirst ? [] : steps
        if opening != nil { page.reviewedNavigation = TaskNavigationDecision(pending.first, on: page) }
    }

    func verifyOpening(_ controller: TaskController, on page: TaskPage) throws {
        try controller.start?.verifyDestination(page)
        try requireContext(controller.gate, on: page)
        try verifyCriteria(controller, on: page)
    }

    func verifyCriteria(_ controller: TaskController, on page: TaskPage) throws {
        guard controller.entry == .delegated, !pending.isEmpty else { return }
        let checks = controller.criteria
        let heading = checks.scopeTitle
        let titleMenu = pending.first?.kind == .navigate && heading != nil &&
            TaskString.key(heading ?? "") == TaskString.key(pending.first?.text ?? "")
        let inspect = titleMenu || (pending.first?.kind == .query && page.scopeMenu(checks) != nil)
        if checks.idle { controller.initialContext?["idleSearch"] = TaskStart.idle(on: page, inspectionOnly: inspect) }
        if let heading {
            let named = page.namedHeading(heading)
            if !named, !page.matchesScopeTitle(heading, lines: (try? page.vision().lines) ?? []) {
                // Keep the plan on hold if the opening title is only visible
                // in one channel or the requested object isn't on this page.
                controller.proposed = pending
                pending.removeAll()
                controller.stoppedAt = "task_initial_context"
                return
            }
            controller.initialContext?["titleChecked"] = true
        }
        controller.initialContext?["checkedOn"] = page.frame.observation
    }
}
