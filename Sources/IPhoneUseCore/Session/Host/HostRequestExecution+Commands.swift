import Foundation

extension HostRequestExecution {
    func status() throws {
        var status: [String: Any]
        if request["connecting"] as? Bool == true, let runner = backend as? XCTestBackend {
            status = try runner.status(connecting: true)
        } else {
            status = try backend.status()
        }
        status.merge(config.modeSelection.result) { _, selected in selected }
        status["diagnostics"] = [
            "available": host.diagnostics != nil,
            "level": host.diagnostics?.preferences.level.rawValue ?? "unavailable",
            "localScreenAndAXHistory": host.diagnostics?.preferences.captureEvidence ?? false
        ] as [String: Any]
        status["support"] = config.modeSelection.mode.support
        status["touchPaste"] = touchPaste.status
        status["textMethodSelection"] = config.modeSelection.mode.support["textMethods"]
        status["textFinishSupported"] = true
        if let warmup = (backend as? AppleDeviceBackend)?.tapWarmup {
            if let preview = status["preview"] as? [String: Any] { warmup.useExisting(preview) }
            warmup.start()
            status["tapPreviewWarmup"] = warmup.reportedStatus
            status["viewer"] = warmup.viewer.status
        }
        response["result"] = status
    }

    func viewer() throws {
        guard let warmup = (backend as? AppleDeviceBackend)?.tapWarmup?.lease
            ?? (backend as? XCTestBackend)?.sessionPreview else {
            throw IPhoneUseError("viewer_unavailable", "A session with a warm preview is required")
        }
        if operation == "viewer-show" {
            try warmup.showViewer()
        } else {
            try warmup.viewer.hide()
        }
        response["result"] = warmup.viewer.status
    }

    func apps() throws {
        response["result"] = try backend.apps().page(
            query: request["query"] as? String, offset: validatedValue(request["offset"], as: Int.self))
        effective = true
    }

    func open() throws {
        if admission.requestedOperation == "task-open" {
            guard let native = backend as? AppleDeviceBackend,
                  let ref = request["reference"] as? String, observations.currentID == ref else {
                throw IPhoneUseError("stale_reference", "Use a current Standard observation")
            }
            let query = validatedValue(request["app"], as: String.self)
            let bundle = try native.launchBundle(query, exact: false)
            response["result"] = try engine.dispatch { try native.openInstalled(bundle) }
        } else {
            response["result"] = try engine.dispatch {
                try backend.open(bundle: validatedValue(request["bundleId"], as: String.self))
            }
        }
        response["outcome"] = "completed"
    }

    func appLifecycle() throws {
        response["result"] = try engine.dispatch {
            try backend.appLifecycle(
                bundle: validatedValue(request["bundleId"], as: String.self), relaunch: operation == "relaunch")
        }
        response["outcome"] = "completed"
        response["requiresObservation"] = true
    }

    func observe() throws {
        let recovery = try host.taskControl.restoreIfRequested(self)
        let visual = reviewRead ?? openingRead
        var result = try engine.observe {
            if let visual, let native = backend as? AppleDeviceBackend, native.adaptiveExecution {
                do {
                    return try native.nextImage(after: visual.source, lease: visual.lease)
                } catch {
                    try native.cancellation.check()
                    return try native.observeForDecision()
                }
            }
            if request["taskSearchResult"] as? Bool == true || request["taskDecisionFrame"] as? Bool == true,
               request["includeTaskFrame"] as? Bool == true,
               let native = backend as? AppleDeviceBackend, native.adaptiveExecution {
                let choice = request["taskChoiceControls"] as? Bool == true
                let point = request["taskPointDecision"] as? Bool == true
                return try native.observeForDecision(demand: point ? .visualPoint : (choice ? .navigation : .full))
            }
            return try backend.observeStandalone()
        }.result
        result["taskControlRecovery"] = recovery
        response["result"] = result
        effective = true
    }

    func inspect() throws {
        if let output = request["output"] as? String {
            response["result"] = try observations.inspectText(
                reference!, outputID: output, byteOffset: validatedValue(request["byteOffset"], as: Int.self))
        } else {
            response["result"] = try observations.inspect(
                reference!, offset: validatedValue(request["offset"], as: Int.self),
                query: request["query"] as? String)
        }
        effective = true
    }

    func preview() throws {
        observations.invalidate("preview_changed")
        response["requiresObservation"] = true
        response["result"] =
            try operation == "preview-start"
            ? backend.startPreview(options: previewOptions) : backend.stopPreview()
        effective = true
    }

    func startRecording() throws {
        observations.invalidate("recording_started")
        response["requiresObservation"] = true
        response["result"] = try backend.startRecording(duration: NativeRecordingOptions.duration(request))
        effective = true
    }

    func stopRecording() throws {
        observations.invalidate("recording_stopped")
        response["requiresObservation"] = true
        let result = try backend.stopRecording(id: validatedValue(request["recordingID"], as: String.self))
        response["result"] = result
        response["ok"] = result["state"] as? String == "completed"
        if response["ok"] as? Bool != true {
            response["error"] =
                result["error"] ?? [
                    "code": "recording_incomplete",
                    "message": "Recording has not completed; inspect status. Do not restart automatically."
                ]
        }
        effective = true
    }
}
