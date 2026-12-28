import Foundation
import AppleNativeBridge

/// These operations have separate transports and a single session owner. Finish
/// both workers even when HID startup throws. Publish nothing before joining.
enum NativeStartup {
    static func prepare(screen: @escaping () -> Void, automation: @escaping () -> Void,
                        control: () throws -> Void) rethrows {
        let group = DispatchGroup()
        let queue = DispatchQueue.global(qos: .userInitiated)
        queue.async(group: group, execute: DispatchWorkItem(block: screen))
        queue.async(group: group, execute: DispatchWorkItem(block: automation))
        defer { group.wait() }
        try control()
    }
}

/// An opportunistic inventory for the first launch. Never share it across owners
/// or use it for explicit app listings. A miss falls through to live discovery.
final class LaunchInventory {
    private let device: String
    private let generation: String
    private let owner: NativeCancellation
    private let stop = NativeCancellation()
    private let group = DispatchGroup()
    private let started = ProcessInfo.processInfo.systemUptime
    private var catalog: AppCatalog?
    private var available = true

    init(device: String, generation: String, cancellation: NativeCancellation,
         read: @escaping (() -> Bool) throws -> AppCatalog) {
        self.device = device
        self.generation = generation
        owner = cancellation
        group.enter()
        DispatchQueue.global(qos: .utility).async { [self] in
            defer { group.leave() }
            let cancelled = { [self] in
                stop.isCancelled || owner.isCancelled || ProcessInfo.processInfo.systemUptime - started > 3
            }
            guard !cancelled() else { return }
            let result = try? read(cancelled)
            if !cancelled() { catalog = result }
        }
    }

    func take(device: String, generation: String, owner: NativeCancellation,
              now: () -> Double = { ProcessInfo.processInfo.systemUptime }) throws -> AppCatalog? {
        try owner.check()
        guard available else { return nil }
        available = false
        defer { catalog = nil }
        guard self.device == device, self.generation == generation, self.owner === owner,
              group.wait(timeout: .now() + .milliseconds(100)) == .success else {
            close()
            try owner.check()
            return nil
        }
        try owner.check()
        guard !stop.isCancelled, (0...4).contains(now() - started) else { return nil }
        return catalog
    }

    func close() {
        stop.cancel()
        group.wait()
        available = false
        catalog = nil
    }
}

extension AppleDeviceBackend {
    func prepareLaunch(device: String) {
        guard adaptiveExecution, hid != nil, !stopped, !cancellation.isCancelled else { return }
        launchInventory = LaunchInventory(device: device, generation: generation, cancellation: cancellation) { stop in
            try AppCatalog(CoreDevice.read(
                ["device", "info", "apps", "--include-all-apps", "--device", device], cancelled: stop, timeout: 3))
        }
    }

    func launchBundle(_ text: String, exact: Bool) throws -> String {
        guard let cli else { throw IPhoneUseError("backend_unavailable", "Native backend not started") }
        let inventory = launchInventory
        launchInventory = nil
        defer { inventory?.close() }
        func resolve(_ catalog: AppCatalog) throws -> String {
            if !exact { return try catalog.taskApplication(text) }
            try catalog.requireInstalled(text)
            return text
        }
        if let cached = try inventory?.take(device: cli.device, generation: generation, owner: cancellation),
           let bundle = try? resolve(cached) { return bundle }
        try cancellation.check()
        return try resolve(apps())
    }
}
