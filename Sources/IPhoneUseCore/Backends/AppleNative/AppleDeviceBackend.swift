import Foundation
import CoreGraphics
import ImageIO
import AppleNativeBridge

final class AppleDeviceBackend: SessionBackend {
    private let config: HostConfiguration
    let paths: SessionPaths
    let cancellation = NativeCancellation()
    let generation = UUID().uuidString
    // Host-scoped rollback for acquisition and input optimizations. No transport or tool changes.
    let adaptiveExecution = ProcessInfo.processInfo.environment["IPHONE_USE_EXECUTION_POLICY"] != "conservative"
    var diagnosticGuardFrame: ((Data) -> Void)?
    let tapFrames = NativeTapFrameWorker()
    var cli: AppleDeviceCLI?
    var failedScreenshotPrewarm: [String: Any]?
    let axpReader: AXPReader?
    private(set) var deviceLock: SessionDeviceLock?
    var axAutomation: AXAutomation?
    var pasteboardTransport: NativeTransport?
    var pasteboard: NativeTextPasteboard?
    var pasteboardError: String?
    var textInsertion: NativeTextInsertion?
    var buttonTransport: NativeTransport?
    var buttonError: NativeHomeServiceFailure?
    private var hidTransport: NativeTransport?
    var openTaskHID: (() throws -> NativeTransport)?
    var hid: NativeHIDAdapter?
    var tunnel: ASPairedTunnel?
    var controlError: String?
    var controlErrorCode: String?
    private var cleanupFacts: [String: Any] = [:]
    var stopped = false
    var tapWarmup: TapPreviewWarmup?
    var launchInventory: LaunchInventory?
    var independentMedia: PreviewCaptureClient?
    private var recordingSupported = false

    let makeButtonTransport: (ASPairedTunnel?) throws -> NativeTransport
    private let makeHID: (NativeTransport, NativeCancellation) -> NativeHIDAdapter

    init(
        config: HostConfiguration, paths: SessionPaths, axpReader: AXPReader? = AXPReader(),
        makeButtonTransport: @escaping (ASPairedTunnel?) throws -> NativeTransport = { tunnel in
            guard let tunnel else {
                throw IPhoneUseError("native_hid_unavailable", "Native tunnel unavailable")
            }
            return try AppleServiceTransport(tunnel: tunnel, service: "com.apple.coredevice.hid.indigo")
        },
        makeHID: @escaping (NativeTransport, NativeCancellation) -> NativeHIDAdapter = {
            NativeHIDAdapter(transport: $0, cancellation: $1)
        }
    ) {
        self.config = config
        self.paths = paths
        self.axpReader = axpReader
        self.makeButtonTransport = makeButtonTransport
        self.makeHID = makeHID
    }
    func start() throws -> [String: Any] {
        let details = try CoreDevice.read(["device", "info", "details", "--device", config.device])
        recordingSupported = ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27
            && ((details["deviceProperties"] as? [String: Any])?["osVersionNumber"] as? String)?
                .hasPrefix("27.") == true
        guard let hardware = details["hardwareProperties"] as? [String: Any],
            hardware["reality"] as? String == "physical", let udid = hardware["udid"] as? String,
            let properties = details["deviceProperties"] as? [String: Any],
            properties["developerModeStatus"] as? String == "enabled",
            let connection = details["connectionProperties"] as? [String: Any],
            connection["pairingState"] as? String == "paired", let address = connection["tunnelIPAddress"] as? String,
            let identifier = details["identifier"] as? String
        else { throw CoreDevice.nativeDeviceUnavailable(details) }
        deviceLock = try SessionDeviceLock(root: paths.directory.deletingLastPathComponent(), device: udid)
        cli = AppleDeviceCLI(device: udid, cancellation: cancellation)
        independentMedia = try PreviewCaptureClient(device: udid)
        var prepared = false
        do {
            guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27,
                (properties["osVersionNumber"] as? String)?.hasPrefix("27.") == true
            else {
                throw IPhoneUseError(
                    "native_protocol_unsupported", "The experimental control adapter targets macOS 27 and iOS 27 only")
            }
            let inventory = try NativeEndpointInventory.read(path: config.nativeEndpointInventory)
            let paired = try ASPairedTunnel(udid: udid, deviceIdentifier: identifier, endpointInventory: inventory)
            tunnel = paired
            try cancellation.check()
            guard paired.deviceAddress == address else {
                throw IPhoneUseError(
                    "native_device_mismatch", "Paired tunnel changed since device discovery; connect again explicitly")
            }
            if adaptiveExecution, axpReader != nil {
                prepared = true
                try startTogether(paired, device: udid, hardware: hardware)
            } else {
                try prepareControl(paired)
            }
        } catch { try recordStartupFailure(error) }
        if axpReader != nil, axAutomation == nil {
            let automation = AXAutomation(device: udid, ownership: deviceLock)
            axAutomation = automation
            automation.start(cancelled: { self.cancellation.isCancelled })
        }
        if tapWarmup == nil {
            configureActionPreview(prewarm: config.prewarmPreview == true, showViewer: config.showPreviewViewer == true)
        }
        if !prepared { prepareObservations(hardware: hardware) }
        let initial = try status()
        prepareLaunch(device: udid)
        return initial
    }

}

extension AppleDeviceBackend {
    private func prepareControl(_ paired: ASPairedTunnel) throws {
        let open = { try AppleServiceTransport(
            tunnel: paired, service: "com.apple.coredevice.hid.universalhidservice") }
        let inputTransport = try open()
        hidTransport = inputTransport
        let input = makeHID(inputTransport, cancellation)
        let display = try NativeDisplay(cli!.read(["device", "info", "displays"]))
        try input.prepare(displayUniqueID: display.uniqueID)
        input.registeredKeyboard = RegisteredKeyboard(transport: input.transport)
        hid = input
        openTaskHID = open
    }

    private final class PreparedScreen { var ready = false }

    private func startTogether(_ paired: ASPairedTunnel, device: String, hardware: [String: Any]) throws {
        let automation = AXAutomation(device: device, ownership: deviceLock)
        axAutomation = automation
        let screen = NativeScreenshotReader.supports(hardware) ? NativeScreenshotReader(device: device) : nil
        let result = PreparedScreen()
        defer {
            if let screen {
                if result.ready && !cancellation.isCancelled {
                    cli?.nativeScreenshot = screen
                } else {
                    failedScreenshotPrewarm = screen.worker.close()
                }
            }
        }
        try NativeStartup.prepare(screen: { [cancellation] in
            if let screen {
                result.ready = (try? screen.worker.prewarm(cancelled: { cancellation.isCancelled })) != nil
            }
        }, automation: { [cancellation] in
            automation.start(cancelled: { cancellation.isCancelled })
        }, control: {
            try prepareControl(paired)
            if config.prewarmPreview == true, config.showPreviewViewer != true, !cancellation.isCancelled {
                configureActionPreview(prewarm: true)
                tapWarmup?.start()
            }
        })
        try? axpReader?.prepare(device: device, cancelled: { self.cancellation.isCancelled })
    }

    private func recordStartupFailure(_ error: Error) throws {
        controlError = (error as NSError).userInfo[NSLocalizedDescriptionKey] as? String ?? String(describing: error)
        controlErrorCode =
            (error as? IPhoneUseError)?.code ?? (error as NSError).userInfo["somaCode"] as? String
            ?? "native_control_unavailable"
        cleanupFacts = [:]
        openTaskHID = nil
        hidTransport?.cancel()
        hid = nil
        cleanupFacts["tunnelReleaseAcknowledged"] =
            tunnel?.close() ?? ((error as NSError).userInfo["tunnelReleaseAcknowledged"] as? Bool ?? true)
        tunnel = nil
        // Explicit observation-only readiness, no Runner fallback or silent input support claim.
        try saveJSON(
            [
                "controlAvailable": false, "error": controlError!, "errorCode": controlErrorCode!,
                "cleanup": cleanupFacts
            ], to: paths.directory.appendingPathComponent("native-control.json"))
    }

    func status() throws -> [String: Any] {
        guard !stopped else { throw IPhoneUseError("backend_unavailable", "Native session closed") }
        let closing = cancellation.isCancelled
        let media = independentMedia?.status()
        let control = controlStatus()
        let recovery = recoveryFields(control)
        var buttons = buttonError?.status ?? ["servicePrepared": buttonTransport != nil, "error": NSNull()]
        let axFailure = axpReader?.homeReleaseFailure
        if let failure = axFailure {
            buttons["errorCode"] = failure.code
            buttons["error"] = failure.description
            buttons["recovery"] = NativeRecovery.reconnectAndObserve.result
        }
        var result: [String: Any] = [
            "backend": "apple-native", "sessionGeneration": generation, "deviceID": cli?.device ?? config.device,
            "captureSourcePolicy": cli?.captureSourcePolicy ?? [:],
            "recording": media?.recording ?? ["state": "idle"],
            "preview": media?.preview ?? ["state": "stopped"],
            "recordingSupport": [
                "supported": recordingSupported,
                "source": "owned_native_rtp", "codec": "hevc",
                "method": "native_rtp"
            ], "capabilities": capabilities(control: control, closing: closing, axBlocked: axFailure != nil),
            "systemButtons": buttons,
            "keyboard": hid?.keyboardStatus ?? [:],
            "textInputMethods": [
                "asciiHID": control.available,
                "imeHID": control.available,
                "inputSourceSwitch": control.available && axpReader != nil,
                "axRetype": control.available && axpReader != nil && deviceLock != nil,
                "unicodePasteboard": control.available && pasteboardError == nil
                    && (pasteboard?.available ?? true)
            ], "textMethodSelection": ["auto", "keys", "paste"], "textModes": ["insert", "replace", "append"],
            "textFinishSupported": true, "textPrepareSupported": true,
            "rsdKeyboardSupported": true, "textCaretConfirmationSupported": true,
            "pressKeys": NativePressKey.allCases.map(\.rawValue),
            "pasteboard": pasteboard?.status ?? [
                "restorePending": false, "policy": NativeTextPasteboard.Policy.configured.rawValue
            ], "runnerStarted": false,
            "axAutomation": axAutomation?.status ?? ["state": "not_started", "cleanupPending": false],
            "serviceTransport": config.nativeEndpointInventory == nil
                ? "apple-coredevice-service-socket" : "apple-paired-tunnel",
            "mediaOwnershipPolicy": "independent_preview_capture",
            "endpointDiscovery": config.nativeEndpointInventory == nil
                ? "apple-coredevice-service-socket" : "supplied-apple-netstat-inventory",
            "validation": "experimental; inspect the after-observation to verify each input"
        ]
        result.merge(recovery) { _, new in new }
        return result
    }
    private func capabilities(control: NativeControlStatus, closing: Bool, axBlocked: Bool) -> [String: Bool] {
        [
            "terminate": !closing, "relaunch": !closing,
            "recording": recordingSupported && !closing, "screenshot": true,
            "tap": control.available, "ax": axpReader != nil && !closing,
            "swipe": control.available, "pinch": control.available,
            "doubleTap": control.available, "longPress": control.available,
            "home": control.available && buttonError == nil && !axBlocked,
            "text": control.available, "press": control.available
        ]
    }

    func apps() throws -> AppCatalog {
        guard let cli else { throw IPhoneUseError("backend_unavailable", "Native backend not started") }
        return try AppCatalog(cli.read(["device", "info", "apps", "--include-all-apps"]))
    }
    func open(bundle: String) throws -> [String: Any] {
        try openInstalled(launchBundle(bundle, exact: true))
    }
    func openInstalled(_ bundle: String) throws -> [String: Any] {
        guard let cli else { throw IPhoneUseError("backend_unavailable", "Native backend not started") }
        do {
            let result = try cli.read(["device", "process", "launch", "--activate"], trailingArguments: [bundle])
            return [
                "bundleId": bundle, "transportStatus": "acknowledged", "verificationStatus": "not_checked",
                "foregroundConfirmed": false, "launch": result
            ]
        } catch {
            throw ActionFailure(
                code: "native_launch_uncertain", description: "Launch result is uncertain: \(error)",
                possiblyExecuted: true, requiresObservation: true)
        }
    }
    func appLifecycle(bundle: String, relaunch: Bool) throws -> [String: Any] {
        guard let cli else { throw IPhoneUseError("backend_unavailable", "Native backend not started") }
        guard pasteboard?.status["restorePending"] as? Bool != true else {
            throw IPhoneUseError(
                "native_pasteboard_pending",
                "Inspect the paste result and text-finish before closing or relaunching its app")
        }
        return try NativeAppLifecycle(
            read: { arguments, tail, timeout in
                try cli.read(arguments, trailingArguments: tail, timeout: max(1, Int(ceil(timeout))))
            }, checkCancellation: { try self.cancellation.check() }
        ).run(bundle: bundle, relaunch: relaunch)
    }
    func cancelCurrent() { cancellation.cancel() }
    func stop() -> [String: Any] {
        if stopped { return cleanupFacts }
        stopped = true
        cancellation.cancel()
        launchInventory?.close()
        launchInventory = nil
        var result = hid?.release() ?? ["releaseRequired": false, "releaseUncertain": false]
        let observations = closeObservations()
        result["observationConnections"] = observations
        do { try tapWarmup?.release(reason: "closed") } catch {
            result["prewarmCleanupAcknowledged"] = false
            result["prewarmCleanupError"] = String(describing: error)
        }
        if let tapWarmup { result["viewerCleanupAcknowledged"] = !tapWarmup.viewer.cleanupPending }
        result.merge(independentMedia?.close() ?? ["recordingCleanupAcknowledged": true]) { _, new in new }
        result.merge(hid?.closeKeyboard() ?? ["keyboardRemoveAcknowledged": true]) { _, new in new }
        result.merge(pasteboard?.close() ?? ["pasteboardRestoreAcknowledged": true]) { _, new in new }
        pasteboardTransport?.cancel()
        pasteboardTransport = nil
        result.merge(cleanupFacts) { _, new in new }
        hidTransport?.cancel()
        buttonTransport?.cancel()
        openTaskHID = nil
        buttonTransport = nil
        hid = nil
        result["tunnelReleaseAcknowledged"] =
            tunnel?.close() ?? (cleanupFacts["tunnelReleaseAcknowledged"] as? Bool ?? true)
        tunnel = nil
        let automation = axAutomation?.close() ?? ["required": false, "acknowledged": true]
        result["axAutomation"] = automation
        deviceLock = nil
        let connectionsClosed = result["tunnelReleaseAcknowledged"] as? Bool == true
            && result["recordingCleanupAcknowledged"] as? Bool == true
            && result["prewarmCleanupAcknowledged"] as? Bool != false
            && result["viewerCleanupAcknowledged"] as? Bool != false
            && observations["released"] as? Bool == true
        result["connectionsClosed"] = connectionsClosed
        result["shutdownAcknowledged"] = connectionsClosed
            && result["releaseUncertain"] as? Bool != true
            && result["keyboardRemoveAcknowledged"] as? Bool == true
            && result["pasteboardRestoreAcknowledged"] as? Bool == true
            && automation["acknowledged"] as? Bool == true
        result["backendStopped"] = true
        cleanupFacts = result
        return result
    }
}

extension AppleDeviceBackend {
    /// Only called on the host device queue. Keep the same device lock,
    /// paired tunnel, display, observation reader and media ownership.
    func recoverTaskHID(metadata: [String: Any]) throws -> [String: Any] {
        try cancellation.check()
        guard adaptiveExecution, !stopped, controlError == nil, let previous = hid, let openTaskHID,
              let cli, metadata["deviceID"] as? String == cli.device,
              metadata["sessionGeneration"] as? String == generation,
              pasteboard == nil || pasteboard?.finished == true else { throw NativeHIDRecovery.unavailable }
        self.openTaskHID = nil
        let replacement = try NativeHIDRecovery.replace(
            previous, display: metadata["displayUniqueID"] as? String, open: openTaskHID)
        hidTransport = replacement.adapter.transport
        hid = replacement.adapter
        cleanupFacts["taskControlRecovery"] = replacement.facts
        return replacement.facts
    }
}
