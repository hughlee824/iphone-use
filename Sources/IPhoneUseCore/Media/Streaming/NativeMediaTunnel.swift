import Darwin

// A VPN can divert the UDP source lookup away from the paired device.
// Scope both sockets to the same interface only for a unique tunnel match.
enum NativeMediaTunnel {
    struct Interface {
        let index: UInt32
        let flags: UInt32
        let address: in6_addr
    }

    static func interface(for device: in6_addr) throws -> UInt32? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(first) }
        var interfaces: [Interface] = []
        var cursor = list
        while let entry = cursor?.pointee {
            cursor = entry.ifa_next
            guard let addr = entry.ifa_addr, addr.pointee.sa_family == AF_INET6,
                  addr.pointee.sa_len >= MemoryLayout<sockaddr_in6>.size else { continue }
            let address = addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
            let index = if_nametoindex(entry.ifa_name)
            interfaces.append(Interface(index: index, flags: entry.ifa_flags, address: address))
        }
        return try select(device: device, interfaces: interfaces)
    }

    static func select(device: in6_addr, interfaces: [Interface]) throws -> UInt32? {
        let target = withUnsafeBytes(of: device) { Array($0) }
        // CoreDevice uses a unique-local IPv6 /64. Never match loopback or link-local prefixes.
        guard target[0] & 0xfe == 0xfc else { return nil }
        let required = UInt32(IFF_UP | IFF_POINTOPOINT)
        var selected: UInt32?
        for entry in interfaces where entry.index != 0 && entry.flags & required == required {
            let local = withUnsafeBytes(of: entry.address) { Array($0) }
            guard local != target, local.prefix(8) == target.prefix(8) else { continue }
            if let selected, selected != entry.index {
                throw IPhoneUseError("native_media_socket_failed", "Multiple tunnels match the paired device")
            }
            selected = entry.index
        }
        return selected
    }

    static func bind(_ descriptor: Int32, to index: UInt32?) throws {
        guard var index else { return }
        guard setsockopt(descriptor, IPPROTO_IPV6, IPV6_BOUND_IF, &index, socklen_t(MemoryLayout<UInt32>.size)) == 0
        else { throw IPhoneUseError("native_media_socket_failed", "Cannot bind media to the paired tunnel") }
    }
}
