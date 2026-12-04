import Foundation

extension FrameFingerprint {
    // Post-action readiness only. Compare every pixel outside the fully contained pixel rectangle
    // with the same color tolerance as FrameComparison. Skip the interior without rendering a mask.
    public func changedBoundsOutside(_ region: CGRect, comparedTo current: Self) -> CGRect? {
        let full = CGRect(x: 0, y: 0, width: width, height: height)
        guard width == current.width, height == current.height,
            !region.isNull, !region.isEmpty, full.contains(region) else { return full }
        let left = Int(ceil(region.minX)), right = Int(floor(region.maxX))
        let top = Int(ceil(region.minY)), bottom = Int(floor(region.maxY))
        var bounds = CGRect.null
        pixels.withUnsafeBytes { (first: UnsafeRawBufferPointer) in
            current.pixels.withUnsafeBytes { (second: UnsafeRawBufferPointer) in
                func compare(row: Int, columns: Range<Int>) {
                    guard !columns.isEmpty else { return }
                    let base = (row * width + columns.lowerBound) * 4
                    if memcmp(first.baseAddress!.advanced(by: base), second.baseAddress!.advanced(by: base),
                              columns.count * 4) == 0 { return }
                    var minX = width, maxX = -1
                    for column in columns {
                        let index = (row * width + column) * 4
                        if first[index + 3] == second[index + 3]
                            && FrameComparison.isSmallColorChange(first, second, index: index) { continue }
                        minX = min(minX, column); maxX = max(maxX, column)
                    }
                    if minX <= maxX {
                        bounds = bounds.union(CGRect(x: minX, y: row, width: maxX - minX + 1, height: 1))
                    }
                }
                for row in 0..<height {
                    if row < top || row >= bottom || left >= right {
                        compare(row: row, columns: 0..<width)
                    } else {
                        compare(row: row, columns: 0..<left)
                        compare(row: row, columns: right..<width)
                    }
                }
            }
        }
        return bounds.isNull ? nil : bounds
    }
}
