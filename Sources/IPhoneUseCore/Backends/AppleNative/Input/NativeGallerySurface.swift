import Foundation
import IPhoneUseRunnerSupport

/// For an interior page turn the target is the media pane. Its pixels may
/// animate. Use fixed content above and below it as the visual guard.
struct NativeGallerySurface {
    private let source: Data
    private let anchors: [ScreenRect]
    private let panel: ScreenRect

    init?(_ capture: CapturedObservation, action: DeviceAction, gesture: CoordinateGesture) {
        let context = gesture.screenGuard.context
        let bounds = context.screen.cgRect
        guard action.kind == "swipe", action.usesDefaultSwipeMotion,
              !action.explicitGlobalGuard, !action.explicitRegionGuard, action.dynamicRects == nil,
              action.ignoredScreenRect == nil, action.protectedReferences.isEmpty,
              context.scope == context.screen, context.keyboardCount == 0,
              let end = gesture.end, abs(end.y - gesture.start.y) <= 1,
              abs(end.x - gesture.start.x) >= bounds.width * 0.35,
              gesture.motion?.holdDuration == 0, gesture.motion?.pressDuration == 0,
              let origin = gesture.screenGuard.regions.first?.rect.cgRect,
              let pane = Self.pane(capture, bounds: bounds, path: origin.union(CGRect(origin: end, size: .zero)))
        else { return nil }
        self.init(pane: pane, bounds: bounds, source: capture.screenshot)
    }

    init(pane: CGRect, bounds: CGRect, source: Data) {
        let upper = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: pane.minY - bounds.minY)
        let lower = CGRect(x: bounds.minX, y: pane.maxY, width: bounds.width, height: bounds.maxY - pane.maxY)
        self.source = source
        panel = ScreenRect(pane)
        anchors = [ScreenRect(upper), ScreenRect(lower)]
    }

    static func pane(_ capture: CapturedObservation, bounds: CGRect, path: CGRect? = nil) -> CGRect? {
        let meta = capture.metadata
        guard meta["backend"] as? String == "apple-native", meta["axStatus"] as? String == "available",
              meta["axScope"] as? String == "application", meta["sourceTruncated"] as? Bool == false,
              let bundle = meta["axApplicationBundleId"] as? String, !bundle.isEmpty,
              (meta["sourceBundleId"] as? String ?? bundle) == bundle,
              (meta["foregroundBundleId"] as? String ?? bundle) == bundle,
              let cleanup = meta["axCleanup"] as? TaskReply, let lease = cleanup["connectionLease"] as? TaskReply,
              lease["state"] as? String == "current", let owner = lease["generation"] as? String,
              !owner.isEmpty else { return nil }
        return container(in: capture, bounds: bounds, path: path)
    }

    private static func container(in capture: CapturedObservation, bounds: CGRect, path: CGRect?) -> CGRect? {
        var image: CGRect?
        var containers = [CGRect]()
        for node in capture.nodes where node.attributes["hidden"] as? Bool != true {
            guard node.attributes["keyboardFocus"] as? Bool != true,
                  !["alert", "dialog", "sheet", "action_sheet", "menu", "keyboard", "popover", "key"]
                    .contains(node.role) else { return nil }
            if node.attributes["visible"] as? Bool == false { continue }
            let box = PresentedAX.rect(node.attributes["frame"])
            if let path, node.isControlForListFields ||
                ["link", "slider", "picker", "stepper", "toggle"].contains(node.role) {
                guard let box, !box.intersects(path) else { return nil }
            }
            guard let box, path.map({ box.insetBy(dx: 8, dy: 8).contains($0) }) != false,
                  node.attributes["externalProcessReference"] as? Bool != true else { continue }
            if ["collection_view", "scroll_view"].contains(node.role) { containers.append(box) }
            if node.role == "image", bounds.contains(box), box.width >= bounds.width * 0.6,
               box.height >= bounds.height * 0.28 {
                guard image == nil || image == box else { return nil }
                image = box
            }
        }
        guard let image, containers.contains(where: { $0.contains(image) }),
              hasAnchors(capture, outside: image, in: bounds) else { return nil }
        return image
    }

    private static func hasAnchors(_ capture: CapturedObservation, outside pane: CGRect, in bounds: CGRect) -> Bool {
        guard pane.minY - bounds.minY >= 36, bounds.maxY - pane.maxY >= 36 else { return false }
        var above = false, below = false
        for node in capture.nodes where node.attributes["visible"] as? Bool == true && !node.label.isEmpty {
            guard let rect = PresentedAX.rect(node.attributes["frame"]), bounds.contains(rect) else { continue }
            above = above || rect.maxY <= pane.minY
            below = below || rect.minY >= pane.maxY
        }
        return above && below
    }

    func matches(_ check: ScreenGuard.Check, _ baseline: ScreenGuard, _ image: ScreenImage) -> Bool {
        baseline.regions.count == 2 && check.regionChanges.count == 2 && baseline.ignoredRect == nil
            && matches(image, screen: baseline.context.screen)
    }

    func matches(_ image: ScreenImage, screen: ScreenRect) -> Bool {
        guard let original = try? ScreenImage(png: source) else { return false }
        // Retain both pieces of surrounding UI and a majority of the
        // original media. A replacement panel or a dimming overlay fails.
        return anchors.allSatisfy { matches($0, original, image, screen: screen, majority: false) }
            && matches(panel, original, image, screen: screen, majority: true)
    }

    private func matches(_ rect: ScreenRect, _ original: ScreenImage, _ current: ScreenImage,
                         screen: ScreenRect, majority: Bool) -> Bool {
        guard let before = try? original.rgb(rect: rect, screen: screen, columns: 80, rows: 40),
              let after = try? current.rgb(rect: rect, screen: screen, columns: 80, rows: 40) else { return false }
        var changed = 0, contrast = 0, retained = 0
        for pos in stride(from: 0, to: before.count, by: 3) {
            if (0..<3).contains(where: { abs(Int(before[pos + $0]) - Int(after[pos + $0])) > 22 }) { changed += 1 }
            guard !pos.isMultiple(of: 80 * 3) else { continue }
            let edge = Int(before[pos + 1]) - Int(before[pos - 2])
            if abs(edge) > 24 {
                contrast += 1
                if abs(Int(after[pos + 1]) - Int(after[pos - 2]) - edge) < 20 { retained += 1 }
            }
        }
        let count = before.count / 3
        guard contrast >= 12, retained * 3 >= contrast else { return false }
        return majority ? changed * 2 < count : changed * 100 <= 2 * count
    }
}
