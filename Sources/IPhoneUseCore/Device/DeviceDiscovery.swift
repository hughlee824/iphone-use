import Foundation

// devicectl's JSON file is its supported programmatic interface. Never parse its display table.
enum CoreDevice {
    static func read(
        _ arguments: [String], savingTo output: URL? = nil,
        cancelled: () -> Bool = { false }, trailingArguments: [String] = [], timeout: Int = 20,
        launchEnvironment: [String: String]? = nil, inheritedInput: FileHandle? = nil
    ) throws -> [String: Any] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "iphone-use-discovery-\(UUID().uuidString)")
        try SessionPaths.secureDirectory(directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let resultURL = output ?? directory.appendingPathComponent("result.json")
        let logURL = directory.appendingPathComponent("command.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let log = try FileHandle(forWritingTo: logURL)
        defer { try? log.close() }
        let process = commandProcess(input: inheritedInput ?? .nullDevice, log: log)
        process.arguments = commandArguments(
            arguments, output: resultURL, trailingArguments: trailingArguments, timeout: timeout)
        if let launchEnvironment {
            var environment = ProcessInfo.processInfo.environment.filter {
                !$0.key.hasPrefix("DEVICECTL_CHILD_")
            }
            for (key, value) in launchEnvironment { environment["DEVICECTL_CHILD_" + key] = value }
            process.environment = environment
        }
        try run(process, arguments: arguments, logURL: logURL, timeout: timeout, cancelled: cancelled)
        guard let result = try jsonObject(Data(contentsOf: resultURL))["result"] as? [String: Any] else {
            throw IPhoneUseError("invalid_discovery", "CoreDevice did not return a result object")
        }
        return result
    }

    // AX's related notification tool retains its inherited control lease. Other callers use null
    // stdin, so unrelated discovery/actions/media cannot accidentally extend AX ownership.
    static func commandProcess(input: FileHandle = .nullDevice, log: FileHandle) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.standardInput = input
        process.standardOutput = log
        process.standardError = log
        return process
    }

    private static func run(
        _ process: Process, arguments: [String], logURL: URL, timeout: Int,
        cancelled: () -> Bool
    ) throws {
        let started = ProcessInfo.processInfo.systemUptime
        try process.run()
        let deadline = ProcessInfo.processInfo.systemUptime + Double(timeout) + 5
        while process.isRunning, !cancelled(), ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if process.isRunning {
            let wasCancelled = cancelled()
            process.terminate()
            let stopDeadline = ProcessInfo.processInfo.systemUptime + 2
            while process.isRunning, ProcessInfo.processInfo.systemUptime < stopDeadline {
                Thread.sleep(forTimeInterval: 0.02)
            }
            let forcedKill = process.isRunning
            if forcedKill { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            throw IPhoneUseError(
                wasCancelled ? "coredevice_cancelled" : "coredevice_timeout",
                "CoreDevice process was cancelled or exceeded the host deadline",
                diagnostics: [
                    "process": [
                        "elapsedMs": (ProcessInfo.processInfo.systemUptime - started) * 1000,
                        "hostDeadlineUptime": deadline, "cancelledByCaller": wasCancelled,
                        "terminationRequested": true, "forcedKill": forcedKill, "processExited": true,
                        "exitStatus": process.terminationStatus
                    ]
                ])
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let detail = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
            let failure = commandFailure(arguments, exitCode: process.terminationStatus, output: detail)
            throw IPhoneUseError(
                failure.code, failure.description,
                diagnostics: [
                    "process": [
                        "elapsedMs": (ProcessInfo.processInfo.systemUptime - started) * 1000,
                        "terminationRequested": false, "forcedKill": false, "processExited": true,
                        "exitStatus": process.terminationStatus
                    ]
                ])
        }
    }

    // Launch treats everything after the bundle as application arguments. All tool options,
    // including JSON output and device selection, must precede that positional tail.
    static func commandArguments(
        _ arguments: [String], output: URL, trailingArguments: [String] = [], timeout: Int = 20
    ) -> [String] {
        // Apple rejects tool timeouts below five seconds. The independent host
        // deadline and action preflight deadline still enforce the caller's budget.
        ["devicectl"] + arguments + [
            "--timeout", String(max(5, timeout)), "--quiet", "--json-output", output.path
        ]
            + trailingArguments
    }

    static func commandFailure(_ arguments: [String], exitCode: Int32, output: String) -> IPhoneUseError {
        let operation = arguments.prefix { !$0.hasPrefix("--") }.joined(separator: " ")
        let (code, guidance) = failureGuidance(output)
        return IPhoneUseError(
            code,
            """
            CoreDevice failed during '\(operation)' (exit \(exitCode)). \(guidance)Original error:\
             \(output.suffix(4000))
            """
        )
    }

    private static func failureGuidance(_ output: String) -> (String, String) {
        let detail = output.lowercased()
        let code: String
        let guidance: String
        if detail.contains("invalid active developer path") || detail.contains("invalid developer directory")
            || detail.contains("missing developer_dir path") || detail.contains("invalid developer_dir path")
            || detail.contains("unable to find utility \"devicectl\"")
            || detail.contains("requires xcode, but active developer directory") {
            code = "xcode_unavailable"
            guidance = xcodeGuidance
        } else if detail.contains("license")
            && (detail.contains("have not agreed") || detail.contains("has not been accepted")) {
            code = "xcode_license_required"
            guidance =
                """
                Open Xcode and review its license and first-launch prompts yourself, then retry 'iphone-use\
                 devices'.\u{20}
                """
        } else if detail.contains("operation not permitted") || detail.contains("permission denied") {
            code = "coredevice_access_denied"
            guidance =
                "Access was denied; check host execution permissions. If running in a restricted context, "
                    + """
                    retry read-only 'iphone-use devices' once with approved host permissions before retrying\
                     this operation.\u{20}
                    """
        } else if detail.contains("timed out waiting for coredeviceservice to fully initialize") {
            code = "coredevice_initialization_timeout"
            guidance =
                "This timeout does not establish that the device is disconnected or the service is broken. "
                + "A restricted host execution context can also cause it. If running in a sandbox, compare read-only "
                    + """
                    'iphone-use devices' once with approved host permissions before repeating failed commands\
                     or restarting services.\u{20}
                    """
        } else if detail.range(
            of: #"command timeout of [0-9]+(?:\.[0-9]+)? seconds exceeded"#, options: .regularExpression)
            != nil {
            code = "coredevice_timeout"
            guidance =
                """
                The query deadline does not establish that the device or an existing media stream is\
                 disconnected.\u{20}
                """
        } else {
            code = "coredevice_failed"
            guidance = ""
        }
        return (code, guidance)
    }

    private static var xcodeGuidance: String {

        """
        Install full Xcode with devicectl, finish its first-launch installation, and select it in\
         Xcode Settings > Locations.\u{20}
        """
            + """
            Command Line Tools alone are insufficient. Check xcode-select -p and any DEVELOPER_DIR\
             override in this process.\u{20}
            """
                + """
                Then retry read-only 'iphone-use devices'; standard mode does not require Runner setup or\
                 signing.\u{20}
                """
    }

    // Explain a failed native startup guard using reported facts only. Missing fields
    // must not be presented as proof that trust or Developer Mode is disabled.
    static func nativeDeviceUnavailable(_ details: [String: Any]) -> IPhoneUseError {
        let connection = details["connectionProperties"] as? [String: Any] ?? [:]
        let properties = details["deviceProperties"] as? [String: Any] ?? [:]
        if connection["pairingState"] as? String == "unpaired" {
            return IPhoneUseError(
                "device_not_paired",
                """
                The selected device is unpaired. Connect it by USB, unlock it and complete the Trust This\
                 Computer prompt on the iPhone; then run 'iphone-use devices' and connect again. Standard mode\
                 does not need Runner setup.
                """
            )
        }
        if properties["developerModeStatus"] as? String == "disabled" {
            return IPhoneUseError(
                "developer_mode_disabled",
                """
                Apple reports Developer Mode disabled. Enable it on the iPhone in Settings > Privacy &\
                 Security > Developer Mode, complete the system prompts, unlock and connect again. Standard\
                 mode does not need Runner signing.
                """
            )
        }
        return IPhoneUseError(
            "native_device_unavailable",
            """
            Apple did not report all required physical-device, pairing, Developer Mode and CoreDevice tunnel\
             facts. Check 'iphone-use devices', the selected device ID, USB connection and device\
             authorization prompts, then connect again. Missing facts do not prove a permission denial; no\
             Runner setup is required for standard mode.
            """
        )
    }
}

public enum DeviceDiscovery {
    public static func devices() throws -> [[String: Any]] {
        try devices(from: inventory { try CoreDevice.read(["list", "devices"], timeout: $0) })
    }

    /// Only the read-only inventory may retry a short, closed XPC interruption. Neither the
    /// process environment nor the selection rules change. A timeout or denial is final.
    static func inventory(read: (Int) throws -> [String: Any]) throws -> [String: Any] {
        do { return try read(20) } catch let failure as IPhoneUseError {
            guard failure.code == "coredevice_failed",
                  failure.description.contains("Unable to connect to CoreDeviceService"),
                  failure.description.contains("com.apple.Mercury.error error 1001"),
                  let process = failure.diagnostics["process"] as? [String: Any],
                  process["processExited"] as? Bool == true, process["terminationRequested"] as? Bool == false,
                  let elapsed = process["elapsedMs"] as? Double, (0.0...2000.0).contains(elapsed) else {
                throw failure
            }
            // A complete second inventory is the only authority. Never cache a partial device list.
            do { return try read(5) } catch let second as IPhoneUseError {
                var facts = second.diagnostics
                facts["firstInventoryInterruption"] = process
                throw IPhoneUseError(second.code, second.description, diagnostics: facts)
            }
        }
    }

    static func devices(from result: [String: Any]) throws -> [[String: Any]] {
        guard let devices = result["devices"] as? [[String: Any]] else {
            throw IPhoneUseError("invalid_discovery", "CoreDevice did not return a device list")
        }
        var rows: [(id: String, value: [String: Any])] = []
        for device in devices {
            let hardware = device["hardwareProperties"] as? [String: Any] ?? [:]
            let properties = device["deviceProperties"] as? [String: Any] ?? [:]
            let connection = device["connectionProperties"] as? [String: Any] ?? [:]
            guard let id = (hardware["udid"] as? String) ?? (device["identifier"] as? String), !id.isEmpty
            else {
                throw IPhoneUseError(
                    "invalid_discovery", "CoreDevice returned a device without an identifier")
            }
            var row: [String: Any] = ["id": id]
            row["name"] = properties["name"] as? String ?? NSNull()
            row["osVersion"] = properties["osVersionNumber"] as? String ?? NSNull()
            row["platform"] = hardware["platform"] as? String ?? NSNull()
            row["deviceType"] = hardware["deviceType"] as? String ?? NSNull()
            row["productType"] = hardware["productType"] as? String ?? NSNull()
            row["model"] = hardware["marketingName"] as? String ?? NSNull()
            let facts: [String: Any] = [
                "transport": connection["transportType"] as? String ?? NSNull(),
                "tunnelState": connection["tunnelState"] as? String ?? NSNull(),
                "pairingState": connection["pairingState"] as? String ?? NSNull()
            ]
            row["connection"] = facts
            rows.append((id, row))
        }
        return rows.sorted { $0.id < $1.id }.map(\.value)
    }
}

struct AppCatalog {
    private let apps: [[String: Any]]

    init(_ result: [String: Any]) throws {
        guard let source = result["apps"] as? [[String: Any]] else {
            throw IPhoneUseError("invalid_discovery", "CoreDevice did not return an installed app list")
        }
        apps = try source.map { app in
            guard let bundle = app["bundleIdentifier"] as? String, !bundle.isEmpty else {
                throw IPhoneUseError(
                    "invalid_discovery", "CoreDevice returned an app without a bundle identifier")
            }
            return (bundle, ["bundleId": bundle, "name": app["name"] as? String ?? NSNull()] as [String: Any])
        }.sorted { $0.0 < $1.0 }.map(\.1)
    }

    func taskApplication(_ query: String) throws -> String {
        let matches = apps.filter {
            $0["bundleId"] as? String == query || ($0["name"] as? String)?.caseInsensitiveCompare(query) == .orderedSame
        }
        guard matches.count == 1, let bundle = matches.first?["bundleId"] as? String,
              bundle.range(of: "^[A-Za-z0-9][A-Za-z0-9.-]{0,254}\\z", options: .regularExpression) != nil else {
            throw IPhoneUseError("task_app_unresolved", "Use apps to select one exact installed bundle ID")
        }
        return bundle
    }

    func requireInstalled(_ bundle: String) throws {
        guard apps.contains(where: { $0["bundleId"] as? String == bundle }) else {
            throw IPhoneUseError(
                "app_not_installed",
                "CoreDevice did not list \(bundle) as installed; use apps to choose a bundle ID")
        }
    }

    func page(query: String?, offset: Int) throws -> [String: Any] {
        let matches = apps.filter { app in
            guard let query, !query.isEmpty else { return true }
            return [app["name"], app["bundleId"]].contains {
                ($0 as? String)?.range(of: query, options: .caseInsensitive) != nil
            }
        }
        guard offset >= 0, offset <= matches.count else {
            throw IPhoneUseError("invalid_offset", "App offset must be between 0 and \(matches.count)")
        }
        let end = min(matches.count, offset + 50)
        return [
            "apps": Array(matches[offset..<end]), "total": matches.count, "offset": offset,
            "nextOffset": end < matches.count ? end : NSNull()
        ]
    }
}
