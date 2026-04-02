import Foundation
import Combine
import Darwin

struct MouseBatterySnapshot {
    let batteryPercent: Int
    let isCharging: Bool
    let deviceId: String
    let deviceName: String
    let mileageHours: Double?
    let updatedAt: Date
}

@MainActor
final class MouseBatteryMonitor: ObservableObject {
    @Published private(set) var snapshot: MouseBatterySnapshot?
    @Published private(set) var statusMessage = "Searching for your Logitech mouse..."

    private var refreshTimer: Timer?

    init() {
        refresh()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
    }

    deinit {
        refreshTimer?.invalidate()
    }

    func refresh() {
        statusMessage = "Checking G HUB..."

        Task.detached(priority: .utility) {
            let result = GHubBatteryClient.fetchBatterySnapshot()

            await MainActor.run {
                switch result {
                case .success(let snapshot):
                    self.snapshot = snapshot
                    self.statusMessage = "Updated just now"
                case .failure(let error):
                    self.snapshot = nil
                    self.statusMessage = error.userMessage
                }
            }
        }
    }
}

private enum GHubClientError: Error {
    case connectionFailed
    case handshakeFailed
    case badResponse
    case noMouseFound
    case noBatteryData

    var userMessage: String {
        switch self {
        case .connectionFailed:
            return "G HUB isn't reachable on this Mac right now"
        case .handshakeFailed:
            return "Couldn't open G HUB's local battery service"
        case .badResponse:
            return "G HUB returned an unexpected response"
        case .noMouseFound:
            return "No Logitech mouse was found in G HUB"
        case .noBatteryData:
            return "Battery data wasn't available from G HUB"
        }
    }
}

private enum GHubBatteryClient {
    static func fetchBatterySnapshot() -> Result<MouseBatterySnapshot, GHubClientError> {
        do {
            let socket = GHubSocket()
            defer { socket.close() }

            try socket.connect()
            _ = try? socket.receiveTextFrame()

            let mouse = try findMouse(using: socket)
            let battery = try fetchBatteryState(deviceID: mouse.id, using: socket)

            let snapshot = MouseBatterySnapshot(
                batteryPercent: battery.percentage,
                isCharging: battery.charging,
                deviceId: mouse.id,
                deviceName: mouse.name,
                mileageHours: battery.mileage,
                updatedAt: Date()
            )

            return .success(snapshot)
        } catch let error as GHubClientError {
            return .failure(error)
        } catch {
            return .failure(.badResponse)
        }
    }

    private static func findMouse(using socket: GHubSocket) throws -> (id: String, name: String) {
        let message = GHubMessage(
            msgId: UUID().uuidString,
            verb: "GET",
            path: "/devices/list",
            origin: "frontend"
        )

        try socket.send(message: message)

        guard let response = try socket.receiveMessage(),
              let payload = response["payload"] as? [String: Any],
              let deviceInfos = payload["deviceInfos"] as? [[String: Any]] else {
            throw GHubClientError.badResponse
        }

        if let preferredMouse = deviceInfos.first(where: isPreferredMouse(_:)) {
            return parseMouse(preferredMouse)
        }

        if let firstMouse = deviceInfos.first(where: isMouse(_:)) {
            return parseMouse(firstMouse)
        }

        throw GHubClientError.noMouseFound
    }

    private static func fetchBatteryState(deviceID: String, using socket: GHubSocket) throws -> (percentage: Int, charging: Bool, mileage: Double?) {
        let path = "/battery/\(deviceID)/state"
        let message = GHubMessage(
            msgId: UUID().uuidString,
            verb: "GET",
            path: path,
            origin: "frontend"
        )

        try socket.send(message: message)

        guard let response = try socket.receiveMessage(),
              let payload = response["payload"] as? [String: Any],
              let percentage = payload["percentage"] as? Int else {
            throw GHubClientError.noBatteryData
        }

        let charging = payload["charging"] as? Bool ?? false
        let mileage = payload["mileage"] as? Double

        return (percentage, charging, mileage)
    }

    private static func isPreferredMouse(_ device: [String: Any]) -> Bool {
        let type = device["deviceType"] as? String
        let displayName = (device["displayName"] as? String ?? "") + " " + (device["extendedDisplayName"] as? String ?? "")

        return type == "MOUSE" && displayName.localizedCaseInsensitiveContains("g502")
    }

    private static func isMouse(_ device: [String: Any]) -> Bool {
        device["deviceType"] as? String == "MOUSE"
    }

    private static func parseMouse(_ device: [String: Any]) -> (id: String, name: String) {
        let id = device["id"] as? String ?? "unknown-device"
        let displayName = device["extendedDisplayName"] as? String
        let fallbackName = device["displayName"] as? String

        return (id, displayName ?? fallbackName ?? "Logitech Mouse")
    }
}

private struct GHubMessage: Encodable {
    let msgId: String
    let verb: String
    let path: String
    let origin: String
}

private final class GHubSocket {
    private let host = "127.0.0.1"
    private let port: UInt16 = 9010
    private let timeout: TimeInterval = 3

    private var socketDescriptor: Int32 = -1
    private var pendingReadBuffer = Data()

    func connect() throws {
        socketDescriptor = socket(AF_INET, SOCK_STREAM, 0)

        guard socketDescriptor >= 0 else {
            throw GHubClientError.connectionFailed
        }

        var timeoutValue = timeval(
            tv_sec: Int(timeout),
            tv_usec: 0
        )

        setsockopt(socketDescriptor, SOL_SOCKET, SO_RCVTIMEO, &timeoutValue, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(socketDescriptor, SOL_SOCKET, SO_SNDTIMEO, &timeoutValue, socklen_t(MemoryLayout<timeval>.size))

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr(host))

        let connectResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.connect(socketDescriptor, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        guard connectResult == 0 else {
            throw GHubClientError.connectionFailed
        }

        let key = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) }).base64EncodedString()
        let request = [
            "GET / HTTP/1.1",
            "Host: localhost:9010",
            "Upgrade: websocket",
            "Connection: Upgrade",
            "Sec-WebSocket-Key: \(key)",
            "Sec-WebSocket-Version: 13",
            "Origin: file://",
            "Sec-WebSocket-Protocol: json",
            "Pragma: no-cache",
            "Cache-Control: no-cache",
            "",
            "",
        ].joined(separator: "\r\n")

        try writeString(request)

        let response = try readHandshakeResponse()

        guard response.contains("101 Switching Protocols") else {
            throw GHubClientError.handshakeFailed
        }
    }

    func close() {
        if socketDescriptor >= 0 {
            Darwin.close(socketDescriptor)
            socketDescriptor = -1
        }
    }

    func send(message: some Encodable) throws {
        let data = try JSONEncoder().encode(message)
        try writeWebSocketFrame(opcode: 0x1, payload: data)
    }

    func receiveMessage() throws -> [String: Any]? {
        guard let text = try receiveTextFrame(),
              let data = text.data(using: .utf8),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        return json
    }

    func receiveTextFrame() throws -> String? {
        let header = try readExactly(2)
        let opcode = header[0] & 0x0F
        var payloadLength = Int(header[1] & 0x7F)
        let isMasked = (header[1] & 0x80) != 0

        if payloadLength == 126 {
            let extended = try readExactly(2)
            payloadLength = Int(UInt16(extended[0]) << 8 | UInt16(extended[1]))
        } else if payloadLength == 127 {
            let extended = try readExactly(8)
            payloadLength = extended.reduce(0) { partial, byte in
                (partial << 8) | Int(byte)
            }
        }

        let mask = isMasked ? try readExactly(4) : nil
        var payload = try readExactly(payloadLength)

        if let mask {
            for index in payload.indices {
                payload[index] ^= mask[index % mask.count]
            }
        }

        if opcode == 0x8 {
            return nil
        }

        guard opcode == 0x1 else {
            return nil
        }

        return String(data: payload, encoding: .utf8)
    }

    private func readHandshakeResponse() throws -> String {
        var response = Data()
        let deadline = Date().addingTimeInterval(timeout)

        while Date() < deadline {
            if let chunk = try readAvailableChunk(), !chunk.isEmpty {
                response.append(chunk)

                if let string = String(data: response, encoding: .utf8),
                   string.contains("\r\n\r\n") {
                    return string
                }
            } else {
                Thread.sleep(forTimeInterval: 0.05)
            }
        }

        throw GHubClientError.handshakeFailed
    }

    private func writeWebSocketFrame(opcode: UInt8, payload: Data) throws {
        var frame = Data([0x80 | opcode])
        let payloadLength = payload.count
        let maskKey = Data((0..<4).map { _ in UInt8.random(in: .min ... .max) })

        if payloadLength < 126 {
            frame.append(UInt8(0x80 | payloadLength))
        } else if payloadLength < 65_536 {
            frame.append(0x80 | 126)
            frame.append(UInt8((payloadLength >> 8) & 0xFF))
            frame.append(UInt8(payloadLength & 0xFF))
        } else {
            frame.append(0x80 | 127)

            for shift in stride(from: 56, through: 0, by: -8) {
                frame.append(UInt8((payloadLength >> shift) & 0xFF))
            }
        }

        frame.append(maskKey)

        for (index, byte) in payload.enumerated() {
            frame.append(byte ^ maskKey[index % maskKey.count])
        }

        try writeData(frame)
    }

    private func writeString(_ string: String) throws {
        guard let data = string.data(using: .utf8) else {
            throw GHubClientError.badResponse
        }

        try writeData(data)
    }

    private func writeData(_ data: Data) throws {
        guard socketDescriptor >= 0 else {
            throw GHubClientError.connectionFailed
        }

        var bytesWritten = 0
        let buffer = [UInt8](data)

        while bytesWritten < buffer.count {
            let written = buffer.withUnsafeBytes { rawBuffer in
                let baseAddress = rawBuffer.baseAddress!.assumingMemoryBound(to: UInt8.self)
                return Darwin.send(socketDescriptor, baseAddress.advanced(by: bytesWritten), buffer.count - bytesWritten, 0)
            }

            if written <= 0 {
                throw GHubClientError.connectionFailed
            }

            bytesWritten += written
        }
    }

    private func readExactly(_ length: Int) throws -> Data {
        var data = Data()
        let deadline = Date().addingTimeInterval(timeout)

        while data.count < length && Date() < deadline {
            if let chunk = try readAvailableChunk(), !chunk.isEmpty {
                data.append(chunk)
            } else {
                Thread.sleep(forTimeInterval: 0.02)
            }
        }

        guard data.count >= length else {
            throw GHubClientError.badResponse
        }

        let prefix = data.prefix(length)
        let remainder = data.dropFirst(length)

        if !remainder.isEmpty {
            pendingReadBuffer.insert(contentsOf: remainder, at: pendingReadBuffer.startIndex)
        }

        return Data(prefix)
    }
    private func readAvailableChunk() throws -> Data? {
        if !pendingReadBuffer.isEmpty {
            let data = pendingReadBuffer
            pendingReadBuffer.removeAll(keepingCapacity: true)
            return data
        }

        guard socketDescriptor >= 0 else {
            throw GHubClientError.connectionFailed
        }

        var buffer = [UInt8](repeating: 0, count: 8192)
        let count = Darwin.recv(socketDescriptor, &buffer, buffer.count, 0)

        if count < 0 {
            throw GHubClientError.connectionFailed
        }

        if count == 0 {
            return nil
        }

        return Data(buffer.prefix(count))
    }
}
