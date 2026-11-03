// Copyright © 2026 nithisak (ScreenZT). All rights reserved. See LICENSE.
// Original implementation of the EasyConn/Carbit PXC wire format, written for interoperability.
// Protocol facts were documented by the OpenCfMoto / RideScreen AA projects (see ACKNOWLEDGMENTS.md).
import Foundation

public enum WireError: Error, Equatable {
    case invalidHeader
    case frameTooLarge
}

public enum ByteWire {
    public static func u16(_ bytes: [UInt8], _ index: Int) -> UInt16 {
        UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8
    }
    public static func u32(_ bytes: [UInt8], _ index: Int) -> UInt32 {
        UInt32(bytes[index]) | UInt32(bytes[index + 1]) << 8 |
        UInt32(bytes[index + 2]) << 16 | UInt32(bytes[index + 3]) << 24
    }
    public static func append16(_ n: UInt16, to bytes: inout [UInt8]) {
        bytes.append(UInt8(truncatingIfNeeded: n))
        bytes.append(UInt8(truncatingIfNeeded: n >> 8))
    }
    public static func append32(_ n: UInt32, to bytes: inout [UInt8]) {
        for shift in [0, 8, 16, 24] { bytes.append(UInt8(truncatingIfNeeded: n >> shift)) }
    }
}

public struct PXCFrame: Equatable {
    public let command: UInt32
    public let payload: Data
    public init(_ command: UInt32, _ payload: Data = Data()) {
        self.command = command
        self.payload = payload
    }
    public func encode() -> Data {
        let total = UInt32(payload.count + 16)
        var b: [UInt8] = []
        ByteWire.append32(command, to: &b)
        ByteWire.append32(total, to: &b)
        ByteWire.append32(command ^ total, to: &b)
        ByteWire.append32(0, to: &b)
        b.append(contentsOf: payload)
        return Data(b)
    }
}

public struct MediaRequest: Equatable {
    public let command: Int16
    public let token: UInt32
    public let body: Data
    public init(_ command: Int16, token: UInt32 = 0, body: Data = Data()) {
        self.command = command
        self.token = token
        self.body = body
    }
    public func encode() -> Data {
        var b: [UInt8] = []
        ByteWire.append16(UInt16(bitPattern: command), to: &b)
        ByteWire.append16(UInt16(body.count), to: &b)
        ByteWire.append32(token, to: &b)
        b.append(contentsOf: body)
        return Data(b)
    }
}

/// Maintains its own TCP byte buffer. One receive() may contain partial or many frames.
public struct PXCFrameStream {
    private var buffer = [UInt8]()
    public init() {}
    public mutating func append(_ data: Data) { buffer.append(contentsOf: data) }
    public mutating func next() throws -> PXCFrame? {
        guard buffer.count >= 16 else { return nil }
        let cmd = ByteWire.u32(buffer, 0)
        let len = ByteWire.u32(buffer, 4)
        let magic = ByteWire.u32(buffer, 8)
        guard len >= 16, magic == cmd ^ len else { throw WireError.invalidHeader }
        guard len <= 1024 * 1024 else { throw WireError.frameTooLarge }
        guard buffer.count >= Int(len) else { return nil }
        let payload = Data(buffer[16..<Int(len)])
        buffer.removeFirst(Int(len))
        return PXCFrame(cmd, payload)
    }
}

public struct MediaRequestStream {
    private var buffer = [UInt8]()
    public init() {}
    public mutating func append(_ data: Data) { buffer.append(contentsOf: data) }
    public mutating func next() throws -> MediaRequest? {
        guard buffer.count >= 8 else { return nil }
        let cmd = Int16(bitPattern: ByteWire.u16(buffer, 0))
        let len = Int(ByteWire.u16(buffer, 2))
        let token = ByteWire.u32(buffer, 4)
        guard len <= 32_768 else { throw WireError.frameTooLarge }
        guard buffer.count >= len + 8 else { return nil }
        let body = Data(buffer[8..<(8 + len)])
        buffer.removeFirst(8 + len)
        return MediaRequest(cmd, token: token, body: body)
    }
}

public enum BikeCommands {
    public static let probe: UInt32 = 0x70000010
    public static let probeAck: UInt32 = 0x70000011
    public static let heartbeat: UInt32 = 0x70000000
    public static let heartbeatAck: UInt32 = 0x70000001
    public static let carCtrl: UInt32 = 0x10000
    public static let carData: UInt32 = 0x20000
    public static let clientInfo: UInt32 = 0x10010
    public static let querySpeed: UInt32 = 0x10690
    public static let checkSN: UInt32 = 0x103e0
    public static let checkSNResult: UInt32 = 0x201c0
    public static let appStatusForeground: UInt32 = 0x20020
    public static let huTimeSync: UInt32 = 0x10600
    public static let huQueryTime: UInt32 = 0x10450
}

public struct BikePairing: Equatable {
    public var ssid: String
    public var password: String
    public var modelID: String?
    public var action: Int
    public var name: String?
    public var serial: String?

    public init(ssid: String, password: String, modelID: String? = nil, action: Int = 1, name: String? = nil, serial: String? = nil) {
        self.ssid = ssid
        self.password = password
        self.modelID = modelID
        self.action = action
        self.name = name
        self.serial = serial
    }
    public var requiresPhoneHotspot: Bool { action & 128 != 0 }
    public var isWiFiDirect: Bool { action & 8 != 0 }
    public var isAPMode: Bool { action & 3 != 0 }

    /// Parses classic Carbit/EasyConn query QRs. Other manufacturer encodings are not yet handled.
    public static func parse(_ raw: String) -> BikePairing? {
        let candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: candidate) else { return nil }
        let values = Dictionary((parts.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        let ssid = values["ssid"] ?? ""
        let password = values["pwd"] ?? ""
        let action = Int(values["action"] ?? "1") ?? 1
        // An iPhone cannot programmatically provide a general-purpose AP for action=128.
        guard !ssid.isEmpty || action & 128 != 0 else { return nil }
        return BikePairing(ssid: ssid, password: password,
                           modelID: values["modelid"], action: action,
                           name: values["name"], serial: values["sn"])
    }
}
