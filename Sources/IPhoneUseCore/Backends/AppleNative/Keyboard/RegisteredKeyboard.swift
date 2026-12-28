import Foundation
import CoreFoundation

// The session owns the shared HID connection. Only remove our verified service.
// Never replay a registration or guess the service ID after a lost create reply.
final class RegisteredKeyboard {
    static let invalid = IPhoneUseError("native_keyboard_protocol", "Invalid RemoteXPC keyboard message")
    private let transport: NativeTransport
    static let requestedID: UInt64 = 0x100002001
    private let product = "iPhone-use keyboard " + UUID().uuidString
    private var registeredEntry: NSDictionary?
    private(set) var inventoryVerified = false
    private var attempted = false
    private(set) var registrationMayExist = false
    private(set) var serviceID: UInt64?

    init(transport: NativeTransport) {
        self.transport = transport
    }

    private func envelope(_ payload: [String: Any]) -> [String: Any] {
        ["featureIdentifier": NativeHIDAdapter.feature, "messageType": "Request", "payload": payload]
    }

    func prepare() throws -> UInt64 {
        if let serviceID { return serviceID }
        guard !attempted else {
            throw IPhoneUseError("native_keyboard_unavailable", "RSD registration already attempted; reconnect")
        }
        attempted = true
        let before = try inventory()
        guard !before.contains(where: { identifier($0["_ServiceID"]) == Self.requestedID }) else {
            throw IPhoneUseError("native_keyboard_collision", "Requested keyboard identity is already in use")
        }
        registrationMayExist = true
        let response = try transport.request(envelope(["createService": ["_0": descriptor]]), timeout: 5)
        guard response["error"] == nil else { throw Self.invalid }
        let id: UInt64
        if let assigned = response["serviceID"] {
            guard let valid = identifier(assigned) else { throw Self.invalid }
            id = valid
        } else { id = Self.requestedID }
        guard !before.contains(where: { identifier($0["_ServiceID"]) == id }) else { throw Self.invalid }
        let after = try inventory()
        let listed = after.filter { identifier($0["_ServiceID"]) == id }
        // The device may normalize Product. Bind its explicit create receipt to the
        // single inventory addition on this same exclusive HID connection.
        let prior = Set(before.compactMap { identifier($0["_ServiceID"]) })
        let additions = after.filter { !prior.contains(identifier($0["_ServiceID"]) ?? 0) }
        let matchedName = owns(id, in: after)
        let receipt = identifier(response["serviceID"]) == id && listed.count == 1 && additions.count == 1
            && after.count == before.count + 1
        guard matchedName || receipt else {
            throw IPhoneUseError(
                "native_keyboard_ownership_unknown", "Cannot bind create reply to a new HID service")
        }
        inventoryVerified = matchedName
        registeredEntry = listed.first as NSDictionary?
        serviceID = id
        return id
    }

    func send(_ report: Data) throws {
        guard let serviceID else { throw Self.invalid }
        try transport.send(envelope(["send": ["_0": report, "_1": nativeUInt(serviceID)]]), timeout: 3)
    }

    /// After a terminal channel event we can inspect the same device's
    /// inventory, but never send removeService over a different channel.
    func absent(from services: [[String: Any]]) -> Bool {
        guard registrationMayExist, let serviceID, registeredEntry != nil, !services.isEmpty else { return false }
        let ids = services.compactMap { identifier($0["_ServiceID"]) }
        return ids.count == services.count && Set(ids).count == ids.count && !ids.contains(serviceID)
            && !services.contains { item in
                let storage = item["_CoreDevice_codablePropertyStorage"] as? [String: Any]
                return item["Product"] as? String == product
                    || (storage?["Product"] as? [String: String])?["string"] == product
            }
    }

    func close() -> [String: Any] {
        let required = registrationMayExist
        var facts: [String: Any] = ["keyboardServiceSource": "rsd_registered", "keyboardRemovalRequired": required]
        defer { serviceID = nil }
        if let serviceID {
            do {
                let current = try inventory()
                let listed = current.filter { identifier($0["_ServiceID"]) == serviceID }
                let sameReceipt = !inventoryVerified && listed.count == 1 && registeredEntry?.isEqual(listed[0]) == true
                if owns(serviceID, in: current) || sameReceipt {
                    try transport.send(envelope(["removeService": ["_0": nativeUInt(serviceID)]]), timeout: 3)
                    let remaining = try inventory()
                    registrationMayExist = remaining.contains { identifier($0["_ServiceID"]) == serviceID }
                } else if !current.contains(where: { identifier($0["_ServiceID"]) == serviceID }) {
                    registrationMayExist = false
                }
            } catch { facts["keyboardRemoveError"] = String(describing: error) }
        }
        facts["keyboardRemoveAcknowledged"] = !registrationMayExist
        return facts
    }

    private func inventory() throws -> [[String: Any]] {
        let response = try transport.request(envelope(["connectedServices": [:]]), timeout: 4)
        guard let services = response["connectedServices"] as? [[String: Any]],
            services.allSatisfy({ identifier($0["_ServiceID"]) != nil }) else { throw Self.invalid }
        return services
    }
    private func identifier(_ value: Any?) -> UInt64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
            let id = UInt64(number.stringValue), id > 0 else { return nil }
        return id
    }
    private func owns(_ id: UInt64, in inventory: [[String: Any]]) -> Bool {
        let matches = inventory.filter { identifier($0["_ServiceID"]) == id }
        guard matches.count == 1 else { return false }
        let service = matches[0]
        let storage = service["_CoreDevice_codablePropertyStorage"] as? [String: Any]
        let name = (storage?["Product"] as? [String: String])?["string"]
        return (service["Product"] as? String ?? name) == product
    }

    private var descriptor: [String: Any] {
        // Generic Desktop / Keyboard, six keycodes, eight modifiers and five LED outputs.
        let report = Data([
            0x05, 0x01, 0x09, 0x06, 0xa1, 0x01, 0x05, 0x07, 0x19, 0xe0, 0x29, 0xe7,
            0x15, 0x00, 0x25, 0x01, 0x95, 0x08, 0x75, 0x01, 0x81, 0x02, 0x95, 0x01,
            0x75, 0x08, 0x81, 0x01, 0x05, 0x07, 0x19, 0x00, 0x29, 0xff, 0x15, 0x00,
            0x26, 0xff, 0x00, 0x95, 0x06, 0x75, 0x08, 0x81, 0x00, 0x05, 0x08, 0x19,
            0x01, 0x29, 0x05, 0x15, 0x00, 0x25, 0x01, 0x95, 0x05, 0x75, 0x01, 0x91,
            0x02, 0x95, 0x01, 0x75, 0x03, 0x91, 0x01, 0xc0
        ])
        let usages = ["DeviceUsagePage": 1, "DeviceUsage": 6]
        let storage: [String: Any] = [
            "Manufacturer": ["string": "iPhone-use"], "Product": ["string": product],
            "VendorID": ["int": 0], "ProductID": ["int": 1], "Transport": ["string": "USB"],
            "PrimaryUsagePage": ["int": 1], "PrimaryUsage": ["int": 6],
            "DeviceUsagePairs": ["array": [["dictionary": usages.mapValues { ["int": $0] }]]],
            "ReportDescriptor": ["data": report], "UniversalControlVirtualService": ["bool": true],
            "_ServiceID": ["uint": nativeUInt(Self.requestedID)]
        ]
        return [
            "Product": product, "VendorID": 0, "ProductID": 1, "PrimaryUsagePage": nativeUInt(1),
            "PrimaryUsage": nativeUInt(6), "DeviceUsagePairs": [usages], "_ServiceID": nativeUInt(Self.requestedID),
            "_CoreDevice_codablePropertyStorage": storage
        ]
    }
}
