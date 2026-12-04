import Foundation

enum CastNamespace: String {
    case connection = "urn:x-cast:com.google.cast.tp.connection"
    case heartbeat = "urn:x-cast:com.google.cast.tp.heartbeat"
    case receiver = "urn:x-cast:com.google.cast.receiver"
    case media = "urn:x-cast:com.google.cast.media"
}

enum CastFrameError: Error, Equatable {
    case invalidLength
    case truncated
    case malformedProtobuf
    case unsupportedVersion
}

struct CastMessage: Equatable, Sendable {
    enum Payload: Equatable, Sendable {
        case string(String)
        case binary(Data)
    }

    static let headerLength = 4
    static let maximumBodyLength = 64 * 1024
    let sourceID: String
    let destinationID: String
    let namespace: String
    let payload: Payload

    func encodeFrame() throws -> Data {
        var protobuf = Data([0x08, 0x00]) // CASTV2_1_0
        try Self.appendField(0x12, bytes: sourceID.utf8, to: &protobuf)
        try Self.appendField(0x1a, bytes: destinationID.utf8, to: &protobuf)
        try Self.appendField(0x22, bytes: namespace.utf8, to: &protobuf)
        switch payload {
        case .string(let string):
            protobuf.append(contentsOf: [0x28, 0x00])
            try Self.appendField(0x32, bytes: string.utf8, to: &protobuf)
        case .binary(let data):
            protobuf.append(contentsOf: [0x28, 0x01])
            try Self.appendField(0x3a, bytes: data, to: &protobuf)
        }
        var length = UInt32(protobuf.count).bigEndian
        var frame = withUnsafeBytes(of: &length) { Data($0) }
        frame.append(protobuf)
        return frame
    }

    static func bodyLength(from header: Data) throws -> Int {
        guard header.count == headerLength else { throw CastFrameError.truncated }
        let size = header.reduce(0) { ($0 << 8) | Int($1) }
        guard (1...maximumBodyLength).contains(size) else { throw CastFrameError.invalidLength }
        return size
    }

    static func decodeFrame(_ frame: Data) throws -> Self {
        let size = try bodyLength(from: frame.prefix(headerLength))
        guard frame.count >= headerLength + size else { throw CastFrameError.truncated }
        guard frame.count == headerLength + size else { throw CastFrameError.invalidLength }
        return try decodeBody(frame.dropFirst(headerLength))
    }

    static func decodeBody(_ body: Data) throws -> Self {
        guard (1...maximumBodyLength).contains(body.count) else { throw CastFrameError.invalidLength }
        var reader = ProtobufReader(bytes: body)
        var version: UInt64?
        var sourceID: String?
        var destinationID: String?
        var namespace: String?
        var payloadType: UInt64?
        var payloadString: String?
        var payloadBinary: Data?

        while !reader.isAtEnd {
            let field = try reader.readField()
            switch field.number {
            case 1: version = try reader.readVarint(wire: field.wire)
            case 2: sourceID = try reader.readString(wire: field.wire)
            case 3: destinationID = try reader.readString(wire: field.wire)
            case 4: namespace = try reader.readString(wire: field.wire)
            case 5: payloadType = try reader.readVarint(wire: field.wire)
            case 6: payloadString = try reader.readString(wire: field.wire)
            case 7: payloadBinary = try reader.readData(wire: field.wire)
            default: try reader.skip(field)
            }
        }

        guard let version, let sourceID, !sourceID.isEmpty, let destinationID, !destinationID.isEmpty,
              let namespace, !namespace.isEmpty else { throw CastFrameError.malformedProtobuf }
        guard version == 0 else { throw CastFrameError.unsupportedVersion }
        let payload: Payload
        switch (payloadType, payloadString, payloadBinary) {
        case (0, let string?, nil): payload = .string(string)
        case (1, nil, let binary?): payload = .binary(binary)
        default: throw CastFrameError.malformedProtobuf
        }
        return Self(sourceID: sourceID, destinationID: destinationID, namespace: namespace, payload: payload)
    }

    private static func appendField(_ tag: UInt8, bytes: some Collection<UInt8>, to body: inout Data) throws {
        let count = bytes.count
        guard count <= maximumBodyLength - body.count else { throw CastFrameError.invalidLength }
        body.append(tag)
        var length = count
        while length >= 0x80 {
            body.append(UInt8(length & 0x7f) | 0x80)
            length >>= 7
        }
        body.append(UInt8(length))
        guard count <= maximumBodyLength - body.count else { throw CastFrameError.invalidLength }
        body.append(contentsOf: bytes)
    }
}

private struct ProtobufReader {
    typealias Field = (number: UInt64, wire: UInt64)
    let bytes: Data
    private var index: Data.Index

    init(bytes: Data) {
        self.bytes = bytes
        index = bytes.startIndex
    }

    var isAtEnd: Bool { index == bytes.endIndex }

    mutating func readField() throws -> Field {
        let tag = try readVarint(wire: 0)
        let number = tag >> 3
        guard (1...0x1fff_ffff).contains(number) else { throw CastFrameError.malformedProtobuf }
        return (number, tag & 7)
    }

    mutating func readVarint(wire: UInt64) throws -> UInt64 {
        guard wire == 0 else { throw CastFrameError.malformedProtobuf }
        var value: UInt64 = 0
        for offset in 0..<10 {
            guard !isAtEnd else { throw CastFrameError.malformedProtobuf }
            let byte = bytes[index]
            index += 1
            guard offset < 9 || byte <= 1 else { throw CastFrameError.malformedProtobuf }
            value |= UInt64(byte & 0x7f) << (7 * offset)
            if byte & 0x80 == 0 { return value }
        }
        throw CastFrameError.malformedProtobuf
    }

    mutating func readData(wire: UInt64) throws -> Data {
        guard wire == 2 else { throw CastFrameError.malformedProtobuf }
        let length = try readVarint(wire: 0)
        let range = try take(length)
        return bytes[range]
    }

    mutating func readString(wire: UInt64) throws -> String {
        guard let value = String(data: try readData(wire: wire), encoding: .utf8) else {
            throw CastFrameError.malformedProtobuf
        }
        return value
    }

    mutating func skip(_ field: Field, depth: Int = 0) throws {
        switch field.wire {
        case 0: _ = try readVarint(wire: 0)
        case 1: _ = try take(8)
        case 2:
            let length = try readVarint(wire: 0)
            _ = try take(length)
        case 3:
            guard depth < 16 else { throw CastFrameError.malformedProtobuf }
            while !isAtEnd {
                let nested = try readField()
                if nested.wire == 4 && nested.number == field.number { return }
                try skip(nested, depth: depth + 1)
            }
            throw CastFrameError.malformedProtobuf
        case 5: _ = try take(4)
        default: throw CastFrameError.malformedProtobuf
        }
    }

    private mutating func take(_ length: UInt64) throws -> Range<Data.Index> {
        guard length <= UInt64(bytes.endIndex - index) else { throw CastFrameError.malformedProtobuf }
        let start = index
        index += Int(length)
        return start..<index
    }
}
