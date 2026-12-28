import Foundation

extension TaskExecution {
    func execute(_ step: TaskStep, on page: TaskPage) throws -> TaskPage {
        try validate(page)
        switch step.kind {
        case .refresh:
            // A result still loading needs another picture. Do not perform
            // a semantic ranking on the unresolved plan between images.
            let picture = page.frame.visualReview == true && page.frame.visual &&
                (pending.count == 1 || controller?.review?.steps.count == 1)
            return try refresh(page, for: picture ? .reviewImage : .current)
        case .select, .point:
            guard let controller else { throw TaskPlan.invalid }
            let target = try step.locator?.locate(on: page, decision: controller.decisionFrame)
                ?? page.selection(step, decision: controller.decisionFrame)
            let after = try tap(target, on: page)
            return try confirmTransition(from: page, to: after, target: target)
        case .query: return try query(step, on: full(page))
        case .navigate, .choose: return try navigate(step, on: full(page))
        case .find, .read, .gallery: return try read(step, on: page)
        }
    }

    func tap(_ target: TaskTarget, on page: TaskPage) throws -> TaskPage {
        let point = target.point
        guard !page.frame.visual, page.frame.bounds.contains(point) else { throw Self.noFrame }
        if let sent = releasedTap, sent.image == page.frame.digest,
           abs(sent.point.x - point.x) <= 4, abs(sent.point.y - point.y) <= 4 {
            // This *proposal* sent nothing. Keep the original receipt and
            // exclude only that tap, so another route remains possible.
            throw IPhoneUseError("task_navigation_unconfirmed", "Already tapped here. Inspect the view without replay.")
        }
        let index = trace.count
        let result = try send("tap", ["x": point.x, "y": point.y], from: page)
        trace[index]["selection"] = target.source
        _ = consumeRelease(on: result)
        if page.delegated, trace[index]["outcome"] as? String == "unknown", result.frame.digest == page.frame.digest {
            releasedTap = (page.frame.digest, point)
        }
        return result
    }

    func navigate(_ step: TaskStep, on source: TaskPage, resolved: TaskTarget? = nil) throws -> TaskPage {
        var page = source
        // A pending typeahead row can have the same name as the item
        // about to load. Resolve the actual item on the result page.
        let resultsOnly = page.delegated && step.kind == .choose
        var target = try resolved ?? page.target(step, resultsOnly: resultsOnly)
        // Fetch only if essential information was absent during a transition.
        if target == nil && needsResultRead(step, page: page) {
            let prior = page
            page = try refresh(page, for: step.kind == .choose && submitted != nil ? .searchResult : .current)
            try checkResultScope(step, from: prior, to: page)
            if let controller, page.delegated, step.kind == .choose {
                try remember(page, controller: controller)
            }
            target = try page.target(step, resultsOnly: resultsOnly)
        }
        if target == nil, resultsOnly, page.frame.elements.contains(where: { $0.searchCaption != nil }) {
            controller?.repairHint = "The visible match is autocomplete, not a result. No choice sent. " +
                "Use the current screen to finish the search without retyping or repeating Return."
        }
        guard let target else { throw TaskTarget.missing }
        do {
            return try open(target, for: step, on: page)
        } catch let failure as IPhoneUseError {
            // A local seek or results read can change the page before
            // dispatch. Recover against the actual tap source once.
            guard let controller, controller.entry == .delegated,
                  canRecover(failure, from: page), let fresh = current else { throw failure }
            try checkResultScope(step, from: page, to: fresh)
            try remember(fresh, controller: controller)
            if step.kind == .navigate, fresh.showsTitle(step.text) { return fresh }
            guard let live = try fresh.target(step, resultsOnly: resultsOnly) else { throw TaskTarget.missing }
            return try open(live, for: step, on: fresh)
        }
    }

    private func checkResultScope(_ step: TaskStep, from prior: TaskPage, to page: TaskPage) throws {
        if page.delegated { return }
        if step.kind == .choose, let submitted, controller?.issued.contains(submitted) == true,
           prior.showsQuery(submitted), !page.showsQuery(submitted) {
            throw IPhoneUseError("task_query_changed", "Confirm the results before choosing a row")
        }
    }

    private func open(_ target: TaskTarget, for step: TaskStep, on page: TaskPage) throws -> TaskPage {
        if controller != nil, !page.delegated, step.kind == .navigate, TaskTarget.isSearch(step.text),
           pending.dropFirst().first?.kind == .query {
            try page.checkScope(of: target)
        }
        let next = try tap(target, on: page)
        return try confirmTransition(from: page, to: next, target: target)
    }

    private func needsResultRead(_ step: TaskStep, page: TaskPage) -> Bool {
        if step.kind == .choose, controller?.entry == .delegated,
           let submitted, page.showsQuery(submitted), !page.waitingForBody(of: submitted) {
            // Review this actual result set. Reading it again cannot resolve
            // semantic ranking or choose between two plausible candidates.
            return page.frame.elements.contains { ["progress_indicator", "activity_indicator"].contains($0.role) }
        }
        return page.frame.partial || !page.frame.stable || step.kind == .choose
    }

    func confirmTransition(from page: TaskPage, to next: TaskPage, target: TaskTarget) throws -> TaskPage {
        if page.delegated, !lastInputUnresolved { return next }
        var result = next
        for attempt in 0...1 {
            let old = page.frame
            let fresh = result.frame
            let changedKeyboard = old.hasKeys != fresh.hasKeys
            let departed = !fresh.elements.contains {
                $0.box.contains(target.point) && TaskString.key($0.label) == TaskString.key(target.label)
            }
            let focusChanged = changedKeyboard && next.controlRestoredAfter == nil
            if focusChanged || destinationVisible(from: page, on: result) || result.expanded(target, from: page)
                || (departed && changedContent(from: page, to: result)) {
                lastInputUnresolved = false
                return result
            }
            if attempt == 0 { result = try refresh(result) }
        }
        throw IPhoneUseError("task_navigation_unconfirmed", "No clear destination. Inspect the page, do not tap again.")
    }

    /// A released gesture with its own new observation is enough to attempt
    /// the next, distinct operation. Keep the device's unknown outcome intact.
    /// A lost connection or missing receipt still needs recovery evidence.
    func consumeRelease(on page: TaskPage) -> Bool {
        guard page.delegated, page.controlRestoredAfter == nil,
              lastFacts["afterObservationID"] as? String == page.frame.observation,
              lastFacts["cleanup"] == nil, lastFacts["transportStatus"] as? String == "sent",
              lastFacts["writeUncertain"] as? Bool != true,
              lastFacts["contactReleaseQueued"] as? Bool == true || lastFacts["keyboardReleaseQueued"] as? Bool == true
        else { return false }
        lastInputUnresolved = false
        return true
    }

    // A selected tab may remain on screen. A newly visible destination can
    // confirm the transition without waiting for the tab to disappear.
    private func destinationVisible(from prior: TaskPage, on next: TaskPage) -> Bool {
        if pending.first?.kind == .query, let field = try? next.searchField(), field.focused,
           (try? prior.searchField())?.focused != true { return true }
        if pending.first?.kind == .query, let controller, controller.openedMenu,
           prior.searchControls.isEmpty, (try? next.scopedEntry(controller.criteria)) != nil { return true }
        guard let step = pending.dropFirst().first else { return false }
        switch step.kind {
        case .query:
            return (try? next.searchField()) != nil && (try? prior.searchField()) == nil
        case .find, .navigate, .choose:
            return (try? next.target(step, allowVision: false)) != nil
                && (try? prior.target(step, allowVision: false)) == nil
        case .read:
            // A persistent tab can reveal the requested content in place.
            // Seeing the very same evidence before the tap proves nothing.
            guard controller != nil, !step.terms.isEmpty else { return false }
            func found(on page: TaskPage) -> Bool {
                var evidence = TaskReadingEvidence(step, criteria: TaskCriteria())
                _ = evidence.scanAX(page)
                return evidence.reason == "terms"
            }
            return found(on: next) && !found(on: prior)
        case .gallery, .select, .point, .refresh: return false
        }
    }

    private func changedContent(from source: TaskPage, to target: TaskPage) -> Bool {
        guard source.frame.digest != target.frame.digest else { return false }
        let old = Set(source.labels.map(\.key))
        if !target.labels.isEmpty, !old.isEmpty {
            let new = Set(target.labels.map(\.key))
            if new.subtracting(old).count >= 2 || old.subtracting(new).count >= 2 { return true }
        }
        return (try? target.vision().advanced(from: source.vision())) == true
    }

    static func canReobserve(_ failure: IPhoneUseError) -> Bool {
        ["native_keyboard_focus_unverified", "screen_changed", "target_region_changed", "stale_observation"]
            .contains(failure.code)
    }

    /// Re-resolve only after a positively refused preflight. In particular,
    /// a queued focus tap, paste, press or transport timeout is never repeated.
    func canRecover(_ failure: IPhoneUseError, from page: TaskPage) -> Bool {
        let refused = trace.last { $0["op"] as? String != "observe" }
        let restored = current?.controlRestoredAfter == .refused && refused?["taskControlLoss"] as? String == "refused"
        let source = refused?["sourceObservationID"] as? String
        let tied = source == page.frame.observation || (source == nil &&
            refused?["rejectedObservationID"] as? String == current?.frame.observation)
        guard (Self.canReobserve(failure) && tied) || restored, refused?["outcome"] as? String == "not_dispatched",
            !lastInputUnresolved, lastFacts["focusTapQueued"] as? Bool != true,
            lastFacts["pasteboard"] == nil, lastFacts["transportStatus"] as? String != "sent",
            let fresh = current, fresh !== page, fresh.frame.display == page.frame.display,
            fresh.frame.bundle == scope, !fresh.frame.visual, !fresh.frame.interrupted else { return false }
        return recovered.insert(page.frame.observation).inserted
    }
}
