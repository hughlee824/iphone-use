import AppKit
import ArgumentParser
import IPhoneUseCore

/// Stdin carries the capability once, then stays open for the lifetime of the control host.
struct ViewerCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "_viewer", shouldDisplay: false)

    func run() throws {
        signal(SIGTERM, SIG_DFL)
        let fields = readLine(strippingNewline: false)?.split(separator: " ", omittingEmptySubsequences: false)
        guard let fields, fields.count == 3, fields[2].last == "\n",
            let stream = UUID(uuidString: String(fields[0])), let lease = UUID(uuidString: String(fields[1])),
            let url = PreviewViewerURL.parse(String(fields[2].dropLast())) else {
            reportViewerEvent("failed", reason: "invalidRequest")
            throw ExitCode.failure
        }
        guard PreviewViewerAccess.hostPresent(STDIN_FILENO) else { return }
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            let viewer = PreviewWindow(url: url, stream: stream, lease: lease)
            app.setActivationPolicy(.accessory)
            app.delegate = viewer
            withExtendedLifetime(viewer) { app.run() }
        }
    }
}

func reportViewerEvent(_ event: String, reason: String? = nil, details: [String: Any] = [:]) {
    var fields = details
    fields["event"] = event
    fields["uptime"] = ProcessInfo.processInfo.systemUptime
    fields["reason"] = reason
    guard var data = try? jsonData(fields) else { return }
    data.append(10)
    try? FileHandle.standardOutput.write(contentsOf: data)
}

final class ViewerPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    convenience init(frame: NSRect) {
        self.init(contentRect: frame, styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
                  backing: .buffered, defer: false)
        title = "iPhone-use"
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        level = .normal
        // Normal-level panels otherwise participate in Mission Control. Selecting one
        // can redirect keyboard events to this process even when canBecomeKey is false.
        collectionBehavior = [.transient, .ignoresCycle]
        contentMinSize = NSSize(width: 180, height: 240)
    }
}

@MainActor
private final class PreviewWindow: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let url: URL
    private let stream: UUID
    private let lease: UUID
    private var shown = false
    private var panel: NSPanel?
    private var player: ViewerPlayer?
    private var playback: Task<Void, Never>?
    private var finished = false

    init(url: URL, stream: UUID, lease: UUID) {
        self.lease = lease
        self.url = url
        self.stream = stream
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // No media ownership or stop command. A closed pipe also covers an abruptly killed host.
        DispatchQueue.global().async {
            _ = readLine()
            DispatchQueue.main.async { self.finish("closed", reason: "released") }
        }
        guard let bounds = NSScreen.main?.visibleFrame else { return finish("failed", reason: "noDisplay") }
        let height = min(740, bounds.height - 64)
        let width = min(bounds.width - 32, height * 0.52)
        let rect = NSRect(x: bounds.maxX - width - 16, y: bounds.midY - height / 2, width: width, height: height)
        let panel = ViewerPanel(frame: rect)
        self.panel = panel
        panel.delegate = self
        let surface = ViewerSurface(frame: NSRect(origin: .zero, size: rect.size))
        surface.onFirstDraw = { [weak self] in
            guard self?.finished == false else { return }
            reportViewerEvent("firstFrame")
        }
        panel.contentView = surface
        let player = ViewerPlayer(url: url, stream: stream, lease: lease, surface: surface)
        self.player = player
        player.onReady = { [weak self] in self?.showIfRequested() }
        playback = Task { [weak self] in
            let reason = await player.run()
            if !Task.isCancelled { self?.finish("closed", reason: reason) }
        }
    }

    // Do not order even a blank panel until the first authenticated frame and a live host agree.
    private func showIfRequested() {
        guard !finished, !shown, let panel else { return }
        guard PreviewViewerAccess.hostPresent(STDIN_FILENO) else { return finish("closed", reason: "released") }
        shown = true
        // Raise once without activating the app. Other normal windows can then cover this one.
        panel.orderFrontRegardless()
        reportViewerEvent("visible", details: [
            "isKey": panel.isKeyWindow, "active": NSApp.isActive, "windowNumber": panel.windowNumber
        ])
        player?.setVisible(panel.occlusionState.contains(.visible))
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard shown, !finished, let panel else { return }
        player?.setVisible(panel.occlusionState.contains(.visible))
    }

    func windowDidBecomeKey(_ notification: Notification) {
        reportViewerEvent("didBecomeKey")
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        reportViewerEvent("didBecomeActive")
    }

    func windowWillClose(_ notification: Notification) {
        finish("closed", reason: "user")
    }

    fileprivate func finish(_ event: String, reason: String) {
        guard !finished else { return }
        finished = true
        playback?.cancel()
        player?.stop()
        panel?.orderOut(nil)
        reportViewerEvent(event, reason: reason)
        NSApp.terminate(nil)
    }
}
