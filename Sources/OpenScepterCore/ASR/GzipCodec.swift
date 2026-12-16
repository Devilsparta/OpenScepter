import Foundation
import zlib

public enum GzipError: LocalizedError, Equatable {
    case deflateInitFailed(Int32)
    case deflateFailed(Int32)
    case inflateInitFailed(Int32)
    case inflateFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .deflateInitFailed(let code):
            return "Gzip 压缩初始化失败（zlib code \(code)）"
        case .deflateFailed(let code):
            return "Gzip 压缩失败（zlib code \(code)）"
        case .inflateInitFailed(let code):
            return "Gzip 解压初始化失败（zlib code \(code)）"
        case .inflateFailed(let code):
            return "Gzip 解压失败（zlib code \(code)）"
        }
    }
}

/// Standard RFC 1952 Gzip encoder/decoder backed by system `libz`.
/// Uses `windowBits = 15 + 16` for Gzip header/trailer emission and `15 + 32` for auto Gzip decoding.
public enum GzipCodec {
    private static let chunkSize = 16_384

    public static func compress(_ input: Data) throws -> Data {
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            MAX_WBITS + 16, // 15 + 16 => RFC 1952 Gzip (0x1F 0x8B header + CRC32/ISIZE trailer)
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw GzipError.deflateInitFailed(initStatus)
        }
        defer { deflateEnd(&stream) }

        var output = Data()
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        let status: Int32 = input.withUnsafeBytes { rawBuffer in
            let basePtr = rawBuffer.bindMemory(to: Bytef.self).baseAddress
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: basePtr)
            stream.avail_in = uInt(input.count)

            var ret: Int32 = Z_OK
            repeat {
                let produced: Int = buffer.withUnsafeMutableBytes { outBuf in
                    stream.next_out = outBuf.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    ret = deflate(&stream, Z_FINISH)
                    return chunkSize - Int(stream.avail_out)
                }
                if produced > 0 {
                    output.append(contentsOf: buffer[0..<produced])
                }
            } while ret == Z_OK

            return ret
        }

        guard status == Z_STREAM_END else {
            throw GzipError.deflateFailed(status)
        }
        return output
    }

    public static func decompress(_ input: Data) throws -> Data {
        guard !input.isEmpty else { return Data() }

        var stream = z_stream()
        let initStatus = inflateInit2_(
            &stream,
            MAX_WBITS + 32, // 15 + 32 => automatic RFC 1952 Gzip / zlib header detection
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw GzipError.inflateInitFailed(initStatus)
        }
        defer { inflateEnd(&stream) }

        var output = Data()
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        let status: Int32 = input.withUnsafeBytes { rawBuffer in
            let basePtr = rawBuffer.bindMemory(to: Bytef.self).baseAddress
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: basePtr)
            stream.avail_in = uInt(input.count)

            var ret: Int32 = Z_OK
            repeat {
                let produced: Int = buffer.withUnsafeMutableBytes { outBuf in
                    stream.next_out = outBuf.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    ret = inflate(&stream, Z_NO_FLUSH)
                    return chunkSize - Int(stream.avail_out)
                }
                if produced > 0 {
                    output.append(contentsOf: buffer[0..<produced])
                }
            } while ret == Z_OK

            return ret
        }

        guard status == Z_STREAM_END else {
            throw GzipError.inflateFailed(status)
        }
        return output
    }
}
