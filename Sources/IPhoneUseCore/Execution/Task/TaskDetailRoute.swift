import Foundation

extension TaskPage {
    struct Detail {
        let row: TaskElement
        let detail: String
    }

    /// A named navigation row that already reports a current value is
    /// stronger evidence for a state query than a namesake in another path.
    /// Switches and the trailing accessories of list cells aren't destinations.
    func stateDestination(_ title: String) -> Detail? {
        let choices = frame.elements.compactMap { item -> Detail? in
            guard item.representsRow || item.role == "link", !item.changesState, !item.disabled,
                  item.searchCaption == nil, frame.bounds.contains(item.center),
                  let status = item.stateDetail(title) else { return nil }
            return Detail(row: item, detail: status)
        }
        guard let result = choices.first,
              choices.allSatisfy({ $0.row.rect.matches(result.row.rect) }) else { return nil }
        return result
    }

    /// Dismiss only the current transient filter. Clear inside the field,
    /// a modal close button and an unrelated Back are different operations.
    func dismissFilter(whenLookingFor title: String) -> TaskTarget? {
        guard let field = try? searchField(), let value = field.value, sameTitle(value, title),
              frame.elements.contains(where: {
                  $0.representsRow && TaskString.title($0.label, matches: title, formatted: true)
                      && !sameTitle($0.label, title) && $0.searchCaption == nil
              }), !frame.elements.contains(where: {
                  !$0.isEditor && sameTitle($0.label, title) && $0.searchCaption == nil
              }) else { return nil }
        let names = ["cancel", "close", "dismiss", "取消", "关闭", "關閉", "annuler", "fermer", "cancelar", "cerrar"]
        let candidates = frame.elements.filter {
            !$0.directInput && !$0.changesState && names.contains(TaskString.key($0.label))
                && frame.bounds.contains($0.center) && !$0.box.intersects(field.box)
                && abs(field.box.midY - $0.box.midY) < max(14, field.box.height * 0.6)
                && max($0.box.minX - field.box.maxX, field.box.minX - $0.box.maxX) < field.box.height * 1.5
        }
        return try? TaskTarget.one(candidates.map {
            TaskTarget(point: $0.center, source: "dismiss_filter", label: $0.label)
        })
    }
}

private extension TaskElement {
    func stateDetail(_ title: String) -> String? {
        guard TaskString.title(label, matches: title, formatted: true) else { return nil }
        let caption = TaskString.displayTitle(label)
        let suffix = caption.dropFirst(TaskString.displayTitle(title).count).drop { ",，• ".contains($0) }
        let values = ["on", "off", "enabled", "disabled", "active", "inactive", "connected", "disconnected",
                      "开", "关", "开启", "关闭", "已开启", "已关闭", "開啟", "關閉", "已启用", "已停用",
                      "已连接", "未连接", "activé", "désactivé", "activado", "desactivado", "ein", "aus"]
        if values.contains(String(suffix)) { return String(suffix) }
        if suffix.isEmpty, let value, !value.isEmpty { return value }
        return nil
    }
}

extension TaskExecution {
    // Only a planner-delegated semantic destination can choose this path.
    // The requested search has run. Do not change a literal click, named
    // choice, ranked selection or user-supplied route.
    func detailPage(_ step: TaskStep, on page: TaskPage, controller: TaskController) throws -> TaskPage {
        guard controller.entry == .delegated, step.stateDetail, !controller.navigation.filterClosed,
              let origin = controller.navigation.origin, origin.bundle == page.frame.bundle,
              origin.display == page.frame.display, page.sameTitle(step.text, origin.title),
              page.stateDestination(step.text) == nil,
              let dismiss = page.dismissFilter(whenLookingFor: step.text) else { return page }
        controller.navigation.filterClosed = true
        let result = try tap(dismiss, on: page)
        let next = try confirmTransition(from: page, to: result, target: dismiss)
        controller.navigation.visit(dismiss, from: page, to: next)
        return next
    }
}
