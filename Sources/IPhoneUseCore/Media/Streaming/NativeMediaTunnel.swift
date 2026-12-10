import Darwin

// A VPN can divert the UDP source lookup away from the paired device.
// Scope both sockets to the same interface only for a unique tunnel match.
enum NativeMediaTunnel {
    struct Interface {
        let index: UInt32
        let flags: UInt32
        let address: in6_addr
        let netmask: in6_addr?
        let peer: in6_addr?
    }

    static func interface(for device: in6_addr) throws -> UInt32? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(first) }
        var interfaces: [Interface] = []
        var cursor = list
        while let entry = cursor?.pointee {
            cursor = entry.ifa_next
            guard let address = ipv6(entry.ifa_addr) else { continue }
            interfaces.append(Interface(
                index: if_nametoindex(entry.ifa_name), flags: entry.ifa_flags, address: address,
                netmask: ipv6(entry.ifa_netmask), peer: ipv6(entry.ifa_dstaddr)))
        }
        return try select(device: device, interfaces: interfaces)
    }

    private static func ipv6(_ pointer: UnsafeMutablePointer<sockaddr>?) -> in6_addr? {
        guard let pointer, pointer.pointee.sa_family == AF_INET6,
              pointer.pointee.sa_len >= MemoryLayout<sockaddr_in6>.size else { return nil }
        return pointer.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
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
            // A host-only VPN address can share the first 64 bits without routing to this device.
            if let peer = entry.peer, withUnsafeBytes(of: peer, { $0.contains { $0 != 0 } }) {
                guard withUnsafeBytes(of: peer, { $0.elementsEqual(target) }) else { continue }
            } else {
                guard let mask = entry.netmask, withUnsafeBytes(of: mask, {
                    $0.prefix(8).allSatisfy { $0 == 0xff } && $0.suffix(8).allSatisfy { $0 == 0 }
                }) else { continue }
            }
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
