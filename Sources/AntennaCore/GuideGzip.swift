import Foundation

public enum GuideGzipError: Error, Sendable, Equatable {
    case truncated
    case invalidHeader
    case unsupportedCompressionMethod(UInt8)
    case sizeMismatch(expected: UInt32, actual: UInt32)
}

/// Gzip decompressor built on Foundation's raw-DEFLATE `.zlib` decompression.
public enum GuideGzip {
    /// Decompresses gzip-wrapped data, or returns `data` unchanged if it does not start with `1f 8b`.
    public static func decompress(_ data: Data) throws -> Data {
        guard data.count >= 2 else { return data }
        let isGzip = data.withUnsafeBytes { raw -> Bool in
            let bytes = raw.bindMemory(to: UInt8.self)
            return bytes[0] == 0x1f && bytes[1] == 0x8b
        }
        guard isGzip else { return data }

        // Minimum gzip stream: 10-byte header + 8-byte trailer.
        guard data.count >= 18 else {
            throw GuideGzipError.truncated
        }

        let (payloadRange, expectedSize) = try data.withUnsafeBytes { raw -> (Range<Int>, UInt32) in
            let bytes = raw.bindMemory(to: UInt8.self)
            let total = bytes.count
            let trailerStart = total - 8

            let method = bytes[2]
            guard method == 8 else {
                throw GuideGzipError.unsupportedCompressionMethod(method)
            }

            let flags = bytes[3]
            // RFC 1952 reserves bits 5..7; reject unknown header layout.
            guard (flags & 0xe0) == 0 else {
                throw GuideGzipError.invalidHeader
            }

            var offset = 10

            // FEXTRA (bit 2)
            if (flags & 0x04) != 0 {
                guard offset + 2 <= trailerStart else { throw GuideGzipError.truncated }
                let extraLen = Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8)
                offset += 2
                guard offset + extraLen <= trailerStart else { throw GuideGzipError.truncated }
                offset += extraLen
            }

            // FNAME (bit 3)
            if (flags & 0x08) != 0 {
                while offset < trailerStart, bytes[offset] != 0 {
                    offset += 1
                }
                guard offset < trailerStart else { throw GuideGzipError.truncated }
                offset += 1
            }

            // FCOMMENT (bit 4)
            if (flags & 0x10) != 0 {
                while offset < trailerStart, bytes[offset] != 0 {
                    offset += 1
                }
                guard offset < trailerStart else { throw GuideGzipError.truncated }
                offset += 1
            }

            // FHCRC (bit 1)
            if (flags & 0x02) != 0 {
                guard offset + 2 <= trailerStart else { throw GuideGzipError.truncated }
                offset += 2
            }

            guard offset <= trailerStart else { throw GuideGzipError.truncated }

            let isize = UInt32(bytes[trailerStart + 4])
                | (UInt32(bytes[trailerStart + 5]) << 8)
                | (UInt32(bytes[trailerStart + 6]) << 16)
                | (UInt32(bytes[trailerStart + 7]) << 24)

            return (offset..<trailerStart, isize)
        }

        let start = data.index(data.startIndex, offsetBy: payloadRange.lowerBound)
        let end = data.index(data.startIndex, offsetBy: payloadRange.upperBound)
        let deflated = Data(data[start..<end])
        let decompressed = try (deflated as NSData).decompressed(using: .zlib) as Data

        let actualSize = UInt32(truncatingIfNeeded: decompressed.count)
        guard actualSize == expectedSize else {
            throw GuideGzipError.sizeMismatch(expected: expectedSize, actual: actualSize)
        }
        return decompressed
    }
}
