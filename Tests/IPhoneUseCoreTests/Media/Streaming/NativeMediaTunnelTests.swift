import Darwin
import XCTest
@testable import IPhoneUseCore

final class NativeMediaTunnelTests: XCTestCase {
    private func address(_ text: String) -> in6_addr {
        var value = in6_addr()
        XCTAssertEqual(inet_pton(AF_INET6, text, &value), 1)
        return value
    }

    private func interface(_ index: UInt32, _ text: String,
                           flags: Int32 = IFF_UP | IFF_POINTOPOINT) -> NativeMediaTunnel.Interface {
        .init(index: index, flags: UInt32(flags), address: address(text))
    }

    func testSelectsOneDeviceDespiteVPNOtherDeviceAndAliases() throws {
        let device = address("fd12:3456:789a:1::2")
        let unrelated = [
            interface(1, "fdfe:dcba:9877::1"), interface(2, "fd12:3456:789a:2::1"),
            interface(3, "fd12:3456:789a:1::2"), interface(4, "fd12:3456:789a:1::1", flags: IFF_UP),
            interface(5, "fd12:3456:789a:1::1", flags: IFF_POINTOPOINT), interface(0, "fd12:3456:789a:1::1")
        ]
        XCTAssertNil(try NativeMediaTunnel.select(device: device, interfaces: unrelated))
        let tunnel = interface(6, "fd12:3456:789a:1::1")
        let alias = interface(6, "fd12:3456:789a:1::3")
        XCTAssertEqual(try NativeMediaTunnel.select(device: device, interfaces: [tunnel]), 6)
        XCTAssertEqual(try NativeMediaTunnel.select(device: device, interfaces: unrelated + [alias, tunnel]), 6)
        let conflict = interface(7, "fd12:3456:789a:1::4")
        XCTAssertThrowsError(try NativeMediaTunnel.select(device: device, interfaces: [tunnel, conflict]))
        XCTAssertNil(try NativeMediaTunnel.select(device: address("fe80::2"), interfaces: [interface(8, "fe80::1")]))
    }

    func testDarwinSocketBindingAndFailure() throws {
        let descriptor = socket(AF_INET6, SOCK_DGRAM, 0)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        defer { Darwin.close(descriptor) }
        let loopback = if_nametoindex("lo0")
        XCTAssertNotEqual(loopback, 0)
        try NativeMediaTunnel.bind(descriptor, to: loopback)
        var actual: UInt32 = 0
        var size = socklen_t(MemoryLayout<UInt32>.size)
        XCTAssertEqual(getsockopt(descriptor, IPPROTO_IPV6, IPV6_BOUND_IF, &actual, &size), 0)
        XCTAssertEqual(actual, loopback)
        XCTAssertThrowsError(try NativeMediaTunnel.bind(-1, to: loopback))
        XCTAssertNoThrow(try NativeMediaTunnel.bind(-1, to: nil))
    }
}
