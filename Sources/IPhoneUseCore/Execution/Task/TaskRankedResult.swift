import Foundation

extension TaskPage {
    /// A ranked request can run locally only when the current result
    /// supplies both its identity and its kind. Mere image thumbnails do
    /// not distinguish a video from a document.
    func rankedResult(_ step: TaskStep) throws -> TaskTarget? {
        guard step.resultKind == .article, step.first, !frame.interrupted,
              delegated || (!frame.hasKeys && !frame.partial) else { throw TaskTarget.ambiguous }
        let matches = frame.elements.filter { row in
            !row.isEditor && !row.header(in: frame.bounds) && row.box.midY > frame.bounds.height * 0.12
                && TaskString.contains(row.label, step.text)
                && (delegated || step.terms.allSatisfy { TaskString.contains(row.label, $0) })
        }
        let ordered = rowTargets(matches, step: step).sorted {
            ($0.box.minY, $0.box.minX) < ($1.box.minY, $1.box.minX)
        }
        for item in preferredResults(ordered, step: step, label: \.label, box: \.box) {
            guard frame.bounds.contains(item.box), !item.changesState,
                  item.box.height < frame.bounds.height * 0.6 else { throw TaskTarget.ambiguous }
            if sponsored(item.box) { continue }
            switch Self.documentType(item) {
            case .skip: continue
            case .unknown: throw TaskTarget.ambiguous
            case .document:
                guard let hit = try nativeTarget([item], step: step) else { throw TaskTarget.ambiguous }
                return TaskTarget(point: hit.point, source: "ranked_row", label: hit.label)
            }
        }
        return nil
    }

    enum DocumentType { case document, skip, unknown }

    /// Only standalone semantic attributes of this same row count. A
    /// headline containing "video", "photo" or "article" is not a badge.
    static func documentType(_ item: TaskElement) -> DocumentType {
        let parts = Set(item.label.components(separatedBy: CharacterSet(charactersIn: ",，•\n"))
            .map(TaskString.key).filter { !$0.isEmpty })
        let excluded: Set<String> = ["video", "play video", "live stream", "sponsored", "advertisement", "ad",
                                     "视频", "直播", "播放视频", "广告", "影片", "廣告"]
        if !parts.isDisjoint(with: excluded) { return .skip }
        guard parts.count > 1 else { return .unknown }
        let types: Set<String> = ["article", "photo post", "photo gallery", "slideshow", "图文", "圖文", "图集", "相册"]
        return parts.isDisjoint(with: types) ? .unknown : .document
    }
}
