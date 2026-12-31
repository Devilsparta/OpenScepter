import Compression
import Foundation

/// Dual-mode local CAD `.glb` loader (100% open-source compliant: zero proprietary model bytes in repo).
///
/// At runtime, if the local machine has `/Applications/WhisPrompt.app/Contents/MacOS/WhisPrompt`
/// installed, read-only memory-maps the binary, locates the Brotli stream immediately following
/// a known asset marker, decompresses the CAD `.glb` in memory using
/// Apple's native `Compression` framework (`COMPRESSION_BROTLI`), verifies the glTF 2.0 binary
/// header (`"glTF"` magic + `totalLength`), and caches the bytes in RAM.
///
/// When `WhisPrompt.app` is not installed, returns `nil` so the offline WebGL2 stage seamlessly
/// falls back to its built-in chamfered 10-part procedural CAD mesh.
public final class OfficialModelAssetLoader {
    public static let defaultOfficialBinaryPath = "/Applications/WhisPrompt.app/Contents/MacOS/WhisPrompt"
    public static let assetMarkerPath = "/models/wp-handheld-device-1.0.glb"
    public static let assetMarkerPaths = [assetMarkerPath, "/bindings/whisprompt-device.glb"]
    public static let gltfMagic: [UInt8] = [0x67, 0x6C, 0x54, 0x46] // "glTF"
    public static let maxAllowedDecodedBytes: Int = 32 * 1024 * 1024

    public static let shared = OfficialModelAssetLoader()

    private let lock = NSLock()
    private var cachedGLBData: Data?
    private var hasAttemptedDefaultLoad = false

    public init() {}

    /// Loads and caches the official 10-part `.glb` from the default local binary path (if present).
    public func loadCachedOfficialGLB() -> Data? {
        lock.lock()
        if hasAttemptedDefaultLoad {
            let cached = cachedGLBData
            lock.unlock()
            return cached
        }
        lock.unlock()

        let loaded = loadDeviceGLB(fromBinaryAt: Self.defaultOfficialBinaryPath)

        lock.lock()
        cachedGLBData = loaded
        hasAttemptedDefaultLoad = true
        lock.unlock()
        return loaded
    }

    /// Read-only maps `path`, locates a supported marker, decodes its trailing Brotli stream in memory,
    /// and validates the glTF 2.0 `.glb` header. Returns `nil` if absent or invalid.
    public func loadDeviceGLB(fromBinaryAt path: String) -> Data? {
        guard FileManager.default.isReadableFile(atPath: path) else {
            return nil
        }
        let url = URL(fileURLWithPath: path)
        guard let mapped = try? Data(contentsOf: url, options: [.mappedIfSafe]) else {
            return nil
        }
        return Self.extractGLBFromEmbeddedContainer(mapped)
    }

    public static func extractGLBFromEmbeddedContainer(
        _ container: Data,
        markers: [String] = assetMarkerPaths
    ) -> Data? {
        for marker in markers {
            if let glb = extractGLBFromEmbeddedContainer(container, marker: marker) { return glb }
        }
        return nil
    }

    /// A JS string literal may precede the actual Brotli asset in the same binary.
    public static func extractGLBFromEmbeddedContainer(_ container: Data, marker: String) -> Data? {
        let needle = Data(marker.utf8)
        guard !needle.isEmpty else { return nil }
        var start = container.startIndex
        while let match = container.range(of: needle, in: start..<container.endIndex) {
            let offset = match.upperBound - container.startIndex
            if let decoded = decodeBrotliStream(in: container, startingAt: offset),
               let glb = validatedGLBData(decoded) {
                return glb
            }
            start = match.lowerBound + 1
        }
        return nil
    }

    /// Decodes a Brotli-compressed stream starting at `startingAt` inside `source` until the Brotli
    /// end-of-stream marker (`COMPRESSION_STATUS_END`), tolerating arbitrary trailing bytes after the stream.
    public static func decodeBrotliStream(
        in source: Data,
        startingAt offset: Int = 0,
        maxOutputBytes: Int = maxAllowedDecodedBytes
    ) -> Data? {
        guard offset >= 0, offset < source.count else { return nil }

        var stream = compression_stream(
            dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!,
            dst_size: 0,
            src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!,
            src_size: 0,
            state: nil
        )
        let initStatus = compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_BROTLI)
        guard initStatus == COMPRESSION_STATUS_OK else {
            return nil
        }
        defer {
            compression_stream_destroy(&stream)
        }

        let dstChunkSize = 512 * 1024
        let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: dstChunkSize)
        defer { dstBuffer.deallocate() }

        var output = Data()

        let succeeded: Bool = source.withUnsafeBytes { rawBuf in
            guard let basePtr = rawBuf.bindMemory(to: UInt8.self).baseAddress else {
                return false
            }
            let totalAvailable = source.count - offset
            stream.src_ptr = basePtr.advanced(by: offset)
            stream.src_size = totalAvailable

            while true {
                stream.dst_ptr = dstBuffer
                stream.dst_size = dstChunkSize

                let status = compression_stream_process(&stream, 0)
                let produced = dstChunkSize - stream.dst_size
                if produced > 0 {
                    if output.count + produced > maxOutputBytes {
                        return false
                    }
                    output.append(dstBuffer, count: produced)
                }

                switch status {
                case COMPRESSION_STATUS_END:
                    return true
                case COMPRESSION_STATUS_OK:
                    if produced == 0 && stream.src_size == 0 {
                        // Try final flush in case stream ended right at buffer boundary
                        stream.dst_ptr = dstBuffer
                        stream.dst_size = dstChunkSize
                        let finalStatus = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                        let finalProduced = dstChunkSize - stream.dst_size
                        if finalProduced > 0 && output.count + finalProduced <= maxOutputBytes {
                            output.append(dstBuffer, count: finalProduced)
                        }
                        return finalStatus == COMPRESSION_STATUS_END
                    }
                default:
                    return false
                }
            }
        }

        return succeeded && !output.isEmpty ? output : nil
    }

    /// Encodes `raw` using `COMPRESSION_BROTLI` (primarily for deterministic unit testing).
    public static func encodeBrotli(_ raw: Data) -> Data? {
        guard !raw.isEmpty else { return nil }
        let dstCapacity = max(4096, raw.count + raw.count / 4 + 1024)
        var dst = Data(count: dstCapacity)
        let encodedSize: Int = raw.withUnsafeBytes { srcBuf in
            guard let srcPtr = srcBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return dst.withUnsafeMutableBytes { dstBuf in
                guard let dstPtr = dstBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(
                    dstPtr,
                    dstCapacity,
                    srcPtr,
                    raw.count,
                    nil,
                    COMPRESSION_BROTLI
                )
            }
        }
        guard encodedSize > 0 else { return nil }
        dst.count = encodedSize
        return dst
    }

    /// Validates glTF 2.0 binary `.glb` header (`magic == "glTF"`, `version == 2`, `totalLength` valid).
    /// Returns trimmed exact `totalLength` slice if valid, otherwise `nil`.
    public static func validatedGLBData(_ data: Data) -> Data? {
        guard data.count >= 12 else { return nil }
        guard data[0] == gltfMagic[0],
              data[1] == gltfMagic[1],
              data[2] == gltfMagic[2],
              data[3] == gltfMagic[3] else {
            return nil
        }

        let version = UInt32(data[4])
            | (UInt32(data[5]) << 8)
            | (UInt32(data[6]) << 16)
            | (UInt32(data[7]) << 24)
        let totalLength = UInt32(data[8])
            | (UInt32(data[9]) << 8)
            | (UInt32(data[10]) << 16)
            | (UInt32(data[11]) << 24)

        guard version == 2, totalLength >= 12, Int(totalLength) <= data.count else {
            return nil
        }
        if Int(totalLength) == data.count {
            return data
        }
        return data.prefix(Int(totalLength))
    }
}
