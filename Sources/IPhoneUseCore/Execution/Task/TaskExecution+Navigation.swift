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
            // A private reading image has no address in the input cache.
            let source = try page.frame.visual ? full(page) : page
            if step.kind == .select, try ObservationReference(step.text).observation == source.frame.observation {
                return try tapReference(step, on: source)
            }
            let target = try step.locator?.locate(on: source, decision: step.pointSource ?? page)
                ?? source.selection(step, decision: step.selectedFrom ?? controller?.decisionFrame)
            return try open(target, on: source)
        case .query: return try query(step, on: full(page)).page
        case .type, .press, .swipe, .pinch, .doubleTap, .longPress:
            return try executeCommand(step, on: page)
        case .navigate, .choose: return try navigate(step, on: full(page))
        case .locate: return try locate(step, on: page)
        case .find, .read, .gallery: return try read(step, on: page)
        }
    }

    // The compact task projection is only one view of the host's current
    // observation. Forward an exact reference even if that view omitted it.
    private func tapReference(_ step: TaskStep, on page: TaskPage) throws -> TaskPage {
        let index = trace.count
        let next = try send("tap", ["reference": step.text], from: page)
        trace[index]["selection"] = "current_selection"
        if consumeRelease(on: next) { return next }
        // A partial receipt can still be explained by the following image.
        // Never try a second tap or a replacement target.
        guard let target = try? page.selection(step, decision: nil) else { return next }
        return try confirmTransition(from: page, to: next, target: target)
    }

    func tap(_ target: TaskTarget, on page: TaskPage) throws -> TaskPage {
        let point = target.point
        guard !page.frame.visual else { throw Self.noFrame }
        let index = trace.count
        let result = try send("tap", ["x": point.x, "y": point.y], from: page)
        trace[index]["selection"] = target.source
        _ = consumeRelease(on: result)
        return result
    }

    func navigate(_ step: TaskStep, on source: TaskPage, resolved: TaskTarget? = nil) throws -> TaskPage {
        var page = source
        // A pending typeahead row can have the same name as the item
        // about to load. Resolve the actual item on the result page.
        let resultsOnly = controller != nil && step.kind == .choose
        var target = try resolved ?? page.target(step, resultsOnly: resultsOnly)
        // Fetch only if essential information was absent during a transition.
        for attempt in 0..<2 where target == nil {
            guard needsResultRead(step, page: page, first: attempt == 0) else { break }
            page = try refresh(page, for: step.kind == .choose && submitted != nil ? .searchResult : .current)
            if let controller, step.kind == .choose {
                try remember(page, controller: controller)
            }
            target = try page.target(step, resultsOnly: resultsOnly)
        }
        if target == nil, resultsOnly, page.frame.elements.contains(where: { $0.searchCaption != nil }) {
            controller?.repairHint = "The visible match is autocomplete, not a result. No choice sent. " +
                "Use the current screen to decide how to reach the intended results."
        }
        guard let target else { throw TaskTarget.missing }
        do {
            return try open(target, on: page)
        } catch let failure as IPhoneUseError {
            // A local seek or results read can change the page before
            // dispatch. Recover against the actual tap source once.
            guard let controller, canRecover(failure, from: page), let fresh = current else { throw failure }
            try remember(fresh, controller: controller)
            guard let live = try fresh.target(step, resultsOnly: resultsOnly) else { throw TaskTarget.missing }
            return try open(live, on: fresh)
        }
    }

    private func open(_ target: TaskTarget, on page: TaskPage) throws -> TaskPage {
        let next = try tap(target, on: page)
        let destination = try confirmTransition(from: page, to: next, target: target)
        if let controller, controller.entry == .delegated {
            controller.navigation.visit(target, from: page, to: destination)
        }
        return destination
    }

    private func needsResultRead(_ step: TaskStep, page: TaskPage, first: Bool) -> Bool {
        if step.kind == .choose, let submitted {
            if page.waitingForBody(of: submitted) { return true }
            if first, page.frame.elements.contains(where: { $0.searchCaption != nil }) { return true }
        }
        return first && (!page.frame.stable || page.frame.elements.contains {
            ["progress_indicator", "activity_indicator"].contains($0.role)
        })
    }

    func confirmTransition(from page: TaskPage, to next: TaskPage, target: TaskTarget) throws -> TaskPage {
        if !lastInputUnresolved { return next }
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
        guard releasedInput(on: page) else { return false }
        lastInputUnresolved = false
        return true
    }

    func releasedInput(on page: TaskPage) -> Bool {
        page.controlRestoredAfter == nil && lastFacts["afterObservationID"] as? String == page.frame.observation
            && lastFacts["cleanup"] == nil && lastFacts["transportStatus"] as? String == "sent"
            && lastFacts["writeUncertain"] as? Bool != true
            && (lastFacts["contactReleaseQueued"] as? Bool == true
                || lastFacts["keyboardReleaseQueued"] as? Bool == true)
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
        case .read, .locate:
            // A persistent tab can reveal the requested content in place.
            // Seeing the very same evidence before the tap proves nothing.
            guard controller != nil, !step.terms.isEmpty else { return false }
            func found(on page: TaskPage) -> Bool {
                var evidence = TaskReadingEvidence(step, criteria: TaskCriteria())
                _ = evidence.scanAX(page)
                return evidence.reason == "terms"
            }
            return found(on: next) && !found(on: prior)
        case .gallery, .select, .point, .refresh, .type, .press, .doubleTap, .longPress, .swipe, .pinch: return false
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
        ["screen_changed", "target_region_changed", "stale_observation"].contains(failure.code)
    }

    /// Re-resolve only after a positively refused preflight. In particular,
    /// a queued tap, paste, press or transport timeout is never repeated.
    func canRecover(_ failure: IPhoneUseError, from page: TaskPage) -> Bool {
        let refused = trace.last { $0["op"] as? String != "observe" }
        let restored = current?.controlRestoredAfter == .refused && refused?["taskControlLoss"] as? String == "refused"
        let source = refused?["sourceObservationID"] as? String
        let tied = source == page.frame.observation || (source == nil &&
            refused?["rejectedObservationID"] as? String == current?.frame.observation)
        guard (Self.canReobserve(failure) && tied) || restored, refused?["outcome"] as? String == "not_dispatched",
            !lastInputUnresolved,
            lastFacts["pasteboard"] == nil, lastFacts["transportStatus"] as? String != "sent",
            let fresh = current, fresh !== page, fresh.frame.display == page.frame.display,
            fresh.frame.bundle == scope, !fresh.frame.visual, !fresh.frame.interrupted else { return false }
        return recovered.insert(page.frame.observation).inserted
    }
}
