import Foundation

extension AppleDeviceBackend {
    func prepareObservations(hardware: [String: Any]) {
        guard let cli else { return }
        let prepareAX: () throws -> Void = {
            try self.axpReader?.prepare(device: cli.device, cancelled: { self.cancellation.isCancelled })
        }
        guard NativeScreenshotReader.supports(hardware) else {
            try? prepareAX()
            return
        }
        let screen = NativeScreenshotReader(device: cli.device)
        if prewarmScreenshot(screen.worker, alongside: prepareAX) { cli.nativeScreenshot = screen }
    }

    // One writer on the screenshot queue, read only after the dispatch join.
    private final class ScreenshotPreparation {
        var ready = false
    }

    func prewarmScreenshot(_ worker: NativeObservationWorker, alongside prepareAX: () throws -> Void = {}) -> Bool {
        let result = ScreenshotPreparation()
        let warm = DispatchWorkItem { [cancellation] in
            result.ready = (try? worker.prewarm(cancelled: { cancellation.isCancelled })) != nil
        }
        DispatchQueue.global(qos: .userInitiated).async(execute: warm)
        // AX Automation already finished. Keep AX reader ownership and publication on the host queue.
        try? prepareAX()
        warm.wait()
        guard result.ready, !cancellation.isCancelled else {
            // Even a failed prewarm can have owned a tunnel, DTX connection or USB session.
            failedScreenshotPrewarm = worker.close()
            return false
        }
        return true
    }
    func closeObservations() -> [String: Any] {
        tapFrames.drain()
        let accessibility = axpReader?.close() ?? [:]
        let screen = cli?.nativeScreenshot?.worker.close() ?? failedScreenshotPrewarm ?? [:]
        return ["ax": accessibility, "screenshot": screen, "released": released(accessibility) && released(screen)]
    }
    private func released(_ facts: [String: Any]) -> Bool {
        facts.isEmpty || (facts["connectionClosed"] as? Bool == true && facts["tunnelClosed"] as? Bool == true)
    }
}
