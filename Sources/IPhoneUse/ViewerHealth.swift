import Foundation

/// Match NativePreviewPage.renderHealth. A quiet source can keep its image without being live.
enum ViewerHealth: String {
    case connecting, switching, authorization, authorizationUnknown, authorized, runnerStarting
    case unavailable, firstFrame, waiting, recovering, live

    enum Kind: String { case live, waiting, error }

    var kind: Kind {
        switch self {
        case .live: .live
        case .unavailable: .error
        default: .waiting
        }
    }

    static func resolve(_ state: [String: Any], displayedAge: TimeInterval?) -> Self {
        if state["state"] as? String == "transitioning" { return .switching }
        let connection = state["connection"] as? [String: Any] ?? [:]
        let phase = connection["phase"] as? String
        let authorization = connection["authorization"] as? String
        if phase != "failed" {
            if authorization == "required", connection["requiresUserAction"] as? Bool == true,
               connection["reason"] as? String == "ui_automation_authorization_required",
               connection["monitorAvailable"] as? Bool == true,
               connection["evidence"] as? String == "device_log_exact_runner_pid" { return .authorization }
            if authorization == "unverified" { return .authorizationUnknown }
            if phase == "starting" {
                return authorization == "authenticated" || authorization == "enabled" ? .authorized : .runnerStarting
            }
        }
        guard phase != "failed", state["mediaHealthy"] as? Bool == true,
              (state["error"] as? String ?? "").isEmpty else { return .unavailable }
        guard let age = state["frameAgeSeconds"] as? Double else { return .firstFrame }
        if age > 2 { return .waiting }
        guard let displayedAge, displayedAge <= 4 else { return .recovering }
        return .live
    }

    private var labels: (String, String) {
        switch self {
        case .connecting: ("正在连接…", "Connecting…")
        case .switching: ("正在切换屏幕…", "Switching screens…")
        case .authorization: ("在 iPhone 上授权", "Authorize on your iPhone")
        case .authorizationUnknown: ("请检查 iPhone 上的认证状态", "Check authentication on your iPhone")
        case .authorized: ("授权已完成，正在连接", "Authorized · Connecting")
        case .runnerStarting: ("正在等待 iPhone 就绪", "Waiting for your iPhone")
        case .unavailable: ("连接不可用", "Connection unavailable")
        case .firstFrame: ("等待首帧", "Waiting for first frame")
        case .waiting: ("已连接 · 等待新画面", "Connected · Waiting for a new frame")
        case .recovering: ("正在恢复画面…", "Recovering preview…")
        case .live: ("实时画面", "Live preview")
        }
    }

    func label(chinese: Bool) -> String {
        chinese ? labels.0 : labels.1
    }
}
