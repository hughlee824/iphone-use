import Foundation
import Darwin

// A control process owns its warm preview and recording, never an explicitly opened viewer.
// Include the birth time from the caller so even a PID recycled before admission is distinguishable.
struct CaptureSessionProcess {
    let pid: Int32
    private let birth: String?

    static func fields(generation: String, pid: Int32 = getpid()) throws -> [String: Any] {
        guard let birth = snapshot(pid)?.birth else { throw invalidOwner }
        return ["hostPID": Int(pid), "hostBirth": birth, "captureGeneration": generation]
    }

    init(_ request: [String: Any]) throws {
        guard let number = request["hostPID"] as? NSNumber,
            CFGetTypeID(number) != CFBooleanGetTypeID(), let pid = Int32(number.stringValue), pid > 0
        else { throw Self.invalidOwner }
        self.pid = pid
        let current = Self.snapshot(pid)
        birth = current?.birth
        if request["version"] as? Int == 2 {
            guard let birth, request["hostBirth"] as? String == birth, current?.exited == false
            else { throw Self.invalidOwner }
        }
    }

    var exited: Bool {
        if let current = Self.snapshot(pid) {
            return current.exited || (birth != nil && birth != current.birth)
        }
        // An inventory failure alone is not evidence that the owner exited.
        return kill(pid, 0) == -1 && errno == ESRCH
    }

    private static var invalidOwner: IPhoneUseError {
        IPhoneUseError("invalid_request", "Expected a live control process for media ownership")
    }

    private static func snapshot(_ pid: Int32) -> (birth: String, exited: Bool)? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return ("\(info.pbi_start_tvsec).\(info.pbi_start_tvusec)", info.pbi_status == SZOMB)
    }
}
