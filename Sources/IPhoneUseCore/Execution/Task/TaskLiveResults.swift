import Foundation

/// A focused native filter can already have returned results. A filled
/// search bar or a disappearing keyboard alone establishes nothing.
struct TaskLiveResults {
    let editor: String

    private static let empty: Set<String> = [
        "no matches", "no matches found", "no results", "no results found", "no search results",
        "没有匹配结果", "无匹配结果", "无结果", "无搜索结果", "没有搜索结果", "未找到结果", "未找到匹配项",
        "沒有搜尋結果", "找不到結果", "aucun résultat", "keine ergebnisse", "sin resultados"
    ]

    static func emptyMarker(_ line: String) -> String? {
        let key = TaskString.key(line).trimmingCharacters(in: .punctuationCharacters)
        return empty.contains(key) ? key : nil
    }

    init?(_ page: TaskPage, query: String) {
        let frame = page.frame
        guard !frame.visual, !frame.interrupted,
              let field = try? page.searchField(), field.focused, field.role == "search_field",
              let identity = field.identity, field.value?.utf8.elementsEqual(query.utf8) == true,
              !frame.elements.contains(where: { ["progress_indicator", "activity_indicator"].contains($0.role) })
        else { return nil }
        let messages = frame.elements.filter { item in
            ["text", "static_text", "heading"].contains(item.role) && item.box.minY > field.box.maxY
                && frame.bounds.contains(item.box) && item.box.height < frame.bounds.height / 10
                && Self.resultMarker(item.label) != nil
        }
        guard let message = messages.first, let key = Self.resultMarker(message.label),
              messages.allSatisfy({ Self.resultMarker($0.label) == key })
        else { return nil }
        editor = identity
        if Self.emptyMarker(key) == nil {
            // A count and a result distinguish a positive response from typeahead.
            guard frame.elements.contains(where: {
                ["row", "cell", "list_item", "table_row"].contains($0.role) && !$0.disabled &&
                    $0.box.minY > message.box.maxY && frame.bounds.contains($0.box) &&
                    TaskString.contains($0.label, query) && TaskString.key($0.label) != TaskString.key(query)
            }) else { return nil }
        }
    }

    static func resultMarker(_ text: String) -> String? {
        if let empty = emptyMarker(text) { return empty }
        let key = TaskString.key(text)
        guard key.first?.isNumber == true else { return nil }
        let pattern = #"^[1-9][0-9]{0,5} *(?:results?|matches|match|条结果|个结果|条匹配结果|項結果|筆結果)$"#
        return key.range(of: pattern, options: .regularExpression) == nil ? nil : key
    }

    /// An observed response belongs to this edit when it is new, in the
    /// same search field and attached to the exact query. No extra Return.
    static func appeared(since original: TaskPage, on page: TaskPage, query: String) -> Bool {
        guard let latest = Self(page, query: query),
              let field = try? original.searchField(), field.identity == latest.editor else { return false }
        return !original.labels.contains { resultMarker($0.text) != nil }
    }
}

extension TaskExecution {
    func confirmLiveResult(_ step: TaskStep, original: TaskPage, finished: TaskPage) {
        guard controller?.entry == .delegated, step.submit,
              TaskLiveResults.appeared(since: original, on: finished, query: step.text) else { return }
        submitted = step.text
        controller?.issued.insert(step.text)
        trace[trace.count - 1]["progress"] = "live_search_result"
    }
}
