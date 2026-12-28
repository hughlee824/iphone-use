import Foundation
import Network
import CoreImage
import ImageIO

extension NativePreview {

    func accept(_ connection: NWConnection) {
        guard !closed, connections.count < 8 else { connection.cancel(); return }
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.connections.removeValue(forKey: id); self?.waiting.removeValue(forKey: id)
                self?.waitingGestures.removeValue(forKey: id)
                self?.viewerRequests.remove(id)
                if self?.selectionConnection == id { self?.frameEvents.notify() }
            default: break
            }
        }
        connection.start(queue: queue)
        receive(connection, buffer: Data())
        queue.asyncAfter(deadline: .now() + 3) { [weak connection] in connection?.cancel() }
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, complete, failure in
            guard let self, !self.closed else { connection.cancel(); return }
            var buffer = buffer; buffer.append(data ?? Data())
            guard buffer.count <= 8192, failure == nil else { connection.cancel(); return }
            guard let request = String(data: buffer, encoding: .utf8), request.contains("\r\n\r\n") else {
                if complete { connection.cancel() } else { self.receive(connection, buffer: buffer) }
                return
            }
            self.respond(to: request, on: connection)
        }
    }

    private func respond(to request: String, on connection: NWConnection) {
        let lines = request.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        let host = URL(string: self.url)!.host! + ":" + String(self.listener.port!.rawValue)
        guard parts.count == 3, parts[0] == "GET",
            lines.contains(where: { $0.lowercased() == "host: \(host)" }),
            !lines.contains(where: { $0.lowercased().hasPrefix("origin:") && $0 != "Origin: http://\(host)" })
        else {
            self.send(connection, code: "403 Forbidden", type: "text/plain", data: Data()); return
        }
        let path = String(parts[1]).components(separatedBy: "?")[0]
        let query = URLComponents(string: "http://localhost" + String(parts[1]))?.queryItems ?? []
        guard authorizeViewer(query, path: path, on: connection) else {
            send(connection, code: "403 Forbidden", type: "text/plain", data: Data()); return
        }
        if let expected = query.first(where: { $0.name == "generation" })?.value, expected != generation {
            send(connection, code: "409 Conflict", type: "text/plain", data: Data()); return
        }
        route(path: path, target: String(parts[1]), on: connection)
    }

    private func route(path: String, target: String, on connection: NWConnection) {
        switch path {
        case "/\(self.token)/":
            self.send(connection, type: "text/html; charset=utf-8", data: Data(NativePreviewPage.html.utf8))
        case "/\(self.token)/favicon.png":
            self.send(
                connection, type: "image/png", data: NativePreviewPage.faviconPNG,
                cache: "private, max-age=86400")
        case "/\(self.token)/bezel":
            sendBezel(connection)
        case "/\(self.token)/state":
            self.send(connection, type: "application/json", data: (try? jsonData(observationState(target))) ?? Data())
        case "/\(self.token)/gestures":
            respondWithGestures(to: target, on: connection)
        case "/\(self.token)/frame":
            respondWithFrame(to: target, on: connection)
        default:
            routeObservation(path: path, target: target, on: connection)
        }
    }

    private func routeObservation(path: String, target: String, on connection: NWConnection) {
        switch path {
        case "/\(self.token)/pin":
            sendCurrentPin(connection)
        case "/\(self.token)/input-frame":
            sendInputFrame(connection, target: target)
        case "/\(self.token)/tap-settle":
            sendSettledTap(connection, target: target)
        case "/\(self.token)/tap-refresh":
            sendRefreshedTap(connection, target: target)
        case "/\(self.token)/selected":
            sendPinnedFrame(connection, target: target)
        default: self.send(connection, code: "404 Not Found", type: "text/plain", data: Data())
        }
    }

    private func sendBezel(_ connection: NWConnection) {
        if let data = self.bezel?.png {
            self.send(connection, type: "image/png", data: data, cache: "private, max-age=86400")
        } else {
            self.send(connection, code: "404 Not Found", type: "text/plain", data: Data())
        }
    }

    private func respondWithGestures(to target: String, on connection: NWConnection) {
        let query = URLComponents(string: "http://localhost" + target)?.queryItems
        let after = query?.first(where: { $0.name == "after" })?.value.flatMap(Int.init)
        if let after, after == self.gestures.sequence {
            self.waitingGestures[ObjectIdentifier(connection)] = (
                after, ProcessInfo.processInfo.systemUptime + 1
            )
        } else {
            self.sendGestures(connection, after: after)
        }
    }

    // Each HTTP connection serves one request. Only frame and gesture polls can remain queued.
    func setViewerLease(_ lease: UUID?) {
        queue.sync {
            guard viewerLease != lease else { return }
            viewerLease = lease
            let pending = viewerRequests
            viewerRequests.removeAll()
            for id in pending {
                waiting.removeValue(forKey: id)
                waitingGestures.removeValue(forKey: id)
                if let connection = connections[id] {
                    send(connection, code: "403 Forbidden", type: "text/plain", data: Data())
                }
            }
        }
    }

    private func authorizeViewer(_ query: [URLQueryItem], path: String, on connection: NWConnection) -> Bool {
        let leases = query.filter { $0.name == "viewerLease" }
        if leases.isEmpty { return true }
        guard leases.count == 1, let viewerLease, leases[0].value == viewerLease.uuidString,
            let resource = path.split(separator: "/").last,
            ["state", "frame", "gestures", "bezel"].contains(String(resource)) else { return false }
        viewerRequests.insert(ObjectIdentifier(connection))
        return true
    }

    private func sendFrame(_ connection: NWConnection) {
        if let jpeg, error == nil, receiver?.health()["healthy"] as? Bool == true {
            send(
                connection, type: "image/jpeg", data: jpeg,
                headers:
                    """
                    X-Preview-Rotation: \(jpegRotation)\r\nX-Preview-Active-Width:\
                     \(jpegActiveWidth)\r\nX-Preview-Active-Height: \(jpegActiveHeight)\r\nX-Preview-Sequence:\
                     \(encodedFrames)\r\nX-Preview-Frame-Age-Ms:\
                     \((ProcessInfo.processInfo.systemUptime - (frameAt ?? 0)) * 1000)\r\nX-Preview-Encode-Ms:\
                     \(lastEncodeMs)\r\n
                    """
            )
        } else {
            send(connection, code: "503 Service Unavailable", type: "text/plain", data: Data())
        }
    }

    func flushWaiting() {
        flushWaitingGestures()
        let now = ProcessInfo.processInfo.systemUptime
        for (id, request) in waiting
        where request.sequence != encodedFrames || request.deadline <= now || error != nil {
            waiting.removeValue(forKey: id)
            if let connection = connections[id] { sendFrame(connection) }
        }
    }

    private func sendGestures(_ connection: NWConnection, after: Int?) {
        send(
            connection, type: "application/json",
            data: (try? jsonData(
                gestures.response(after: after, now: ProcessInfo.processInfo.systemUptime))) ?? Data())
    }

    func flushWaitingGestures() {
        let now = ProcessInfo.processInfo.systemUptime
        for (id, request) in waitingGestures
        where request.sequence != gestures.sequence || request.deadline <= now {
            waitingGestures.removeValue(forKey: id)
            if let connection = connections[id] { sendGestures(connection, after: request.sequence) }
        }
    }

    func send(
        _ connection: NWConnection, code: String = "200 OK", type: String, data: Data, headers: String = "",
        cache: String = "no-store"
    ) {
        var viewerHeader = ""
        if viewerRequests.remove(ObjectIdentifier(connection)) != nil, let viewerLease, code == "200 OK" {
            viewerHeader = "X-Preview-Viewer-Lease: \(viewerLease.uuidString)\r\n"
        }
        var response = Data(
            """
            HTTP/1.1 \(code)\r\nContent-Type: \(type)\r\nContent-Length:\
             \(data.count)\r\nX-Preview-Generation: \(generation)\r\n\
            \(viewerHeader)\(headers)Cache-Control: \(cache)\r\nReferrer-Policy:\
             no-referrer\r\nX-Content-Type-Options: nosniff\r\nContent-Security-Policy: default-src 'none';\
             img-src 'self' blob:; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self';\
             frame-ancestors 'none'\r\nConnection: close\r\n\r\n
            """
            .utf8)
        response.append(data)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }
    private func respondWithFrame(to target: String, on connection: NWConnection) {
        let query = URLComponents(string: "http://localhost" + target)?.queryItems
        guard demand.update(query: query ?? [], now: ProcessInfo.processInfo.systemUptime) else {
            send(connection, code: "400 Bad Request", type: "text/plain", data: Data()); return
        }
        refreshResolution()
        if let after = query?.first(where: { $0.name == "after" })?.value.flatMap(Int.init),
            after == self.encodedFrames, self.error == nil {
            self.waiting[ObjectIdentifier(connection)] = (after, ProcessInfo.processInfo.systemUptime + 1)
        } else {
            self.sendFrame(connection)
        }
    }

}
