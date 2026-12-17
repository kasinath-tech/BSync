import Compression
import CryptoKit
import Foundation

public enum ClipboardSyncHelper {
    /// Truncates `text` so its UTF-8 byte representation never exceeds `maxBytes`,
    /// preserving valid character boundaries.
    public static func capUtf8(_ text: String, maxBytes: Int = BSyncProtocol.maxClipboardBytes) -> String {
        guard maxBytes > 0, !text.isEmpty else { return "" }
        if text.utf8.count <= maxBytes {
            return text
        }
        var currentBytes = 0
        var endIndex = text.startIndex
        for idx in text.indices {
            let charByteCount = text[idx].utf8.count
            if currentBytes + charByteCount > maxBytes {
                break
            }
            currentBytes += charByteCount
            endIndex = text.index(after: idx)
        }
        return String(text[..<endIndex])
    }

    public static func sha256Hex(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func isOtpCode(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (4...8).contains(trimmed.count) else { return false }
        return trimmed.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
    }

    /// Compresses `data` into RFC 1950 zlib framing (`0x78 0x9C` + raw DEFLATE + big-endian Adler-32).
    public static func compressZlib(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        let dstCapacity = max(data.count + 128, 512)
        var dstBuffer = [UInt8](repeating: 0, count: dstCapacity)

        let compressedSize: Int = data.withUnsafeBytes { srcRaw in
            guard let srcBase = srcRaw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_encode_buffer(
                &dstBuffer,
                dstCapacity,
                srcBase,
                data.count,
                nil,
                COMPRESSION_ZLIB
            )
        }
        guard compressedSize > 0 else { return nil }

        let checksum = adler32(data)
        var output = Data(capacity: 2 + compressedSize + 4)
        output.append(0x78)
        output.append(0x9C)
        output.append(dstBuffer, count: compressedSize)
        output.append(UInt8((checksum >> 24) & 0xFF))
        output.append(UInt8((checksum >> 16) & 0xFF))
        output.append(UInt8((checksum >> 8) & 0xFF))
        output.append(UInt8(checksum & 0xFF))
        return output
    }

    /// Decompresses RFC 1950 zlib bytes (or raw DEFLATE fallback) using the Compression framework.
    public static func decompressZlib(_ data: Data, maxOutputBytes: Int = BSyncProtocol.maxClipboardBytes * 2) -> Data? {
        guard !data.isEmpty, maxOutputBytes > 0 else { return nil }

        var deflateSlice = data
        var expectedChecksum: UInt32?

        if data.count >= 6 {
            let cmf = data[data.startIndex]
            let flg = data[data.startIndex + 1]
            let cm = cmf & 0x0F
            let cinfo = (cmf >> 4) & 0x0F
            let headerWord = (UInt16(cmf) << 8) | UInt16(flg)
            if cm == 8 && cinfo <= 7 && (headerWord % 31) == 0 {
                let hasDict = (flg & 0x20) != 0
                let payloadStart = data.startIndex + (hasDict ? 6 : 2)
                let trailerStart = data.endIndex - 4
                guard payloadStart < trailerStart else { return nil }
                deflateSlice = data.subdata(in: payloadStart..<trailerStart)
                let b0 = UInt32(data[trailerStart]) << 24
                let b1 = UInt32(data[trailerStart + 1]) << 16
                let b2 = UInt32(data[trailerStart + 2]) << 8
                let b3 = UInt32(data[trailerStart + 3])
                expectedChecksum = b0 | b1 | b2 | b3
            }
        }

        let dstCapacity = maxOutputBytes + 1
        var dstBuffer = [UInt8](repeating: 0, count: dstCapacity)
        let decompressedSize: Int = deflateSlice.withUnsafeBytes { srcRaw in
            guard let srcBase = srcRaw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_decode_buffer(
                &dstBuffer,
                dstCapacity,
                srcBase,
                deflateSlice.count,
                nil,
                COMPRESSION_ZLIB
            )
        }
        guard decompressedSize > 0, decompressedSize <= maxOutputBytes else { return nil }

        let result = Data(dstBuffer.prefix(decompressedSize))
        if let expectedChecksum, adler32(result) != expectedChecksum {
            return nil
        }
        return result
    }

    private static func adler32(_ data: Data) -> UInt32 {
        let mod: UInt32 = 65521
        var s1: UInt32 = 1
        var s2: UInt32 = 0
        for byte in data {
            s1 = (s1 + UInt32(byte)) % mod
            s2 = (s2 + s1) % mod
        }
        return (s2 << 16) | s1
    }
}

/// Tracks the last sent and received clipboard SHA-256 hashes to prevent BLE sync loops.
public final class ClipboardSyncTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var lastSentHash: String?
    private var lastReceivedHash: String?

    public init() {}

    /// Validates, caps to 8 KB UTF-8, and checks whether outgoing `text` should be sent.
    /// Returns the capped text if it differs from the last sent/received hash (or `force == true`), else `nil`.
    public func prepareOutgoing(_ text: String, force: Bool = false) -> String? {
        let capped = ClipboardSyncHelper.capUtf8(text)
        guard !capped.isEmpty else { return nil }
        let hash = ClipboardSyncHelper.sha256Hex(capped)

        return lock.withLock {
            if !force, hash == lastSentHash || hash == lastReceivedHash {
                return nil
            }
            lastSentHash = hash
            if lastReceivedHash != hash {
                lastReceivedHash = nil
            }
            return capped
        }
    }

    /// Validates, caps to 8 KB UTF-8, and checks whether incoming `text` should be written locally.
    /// Returns the capped text if its hash differs from the last sent or received item, else `nil`.
    public func acceptIncoming(_ text: String) -> String? {
        let capped = ClipboardSyncHelper.capUtf8(text)
        guard !capped.isEmpty else { return nil }
        let hash = ClipboardSyncHelper.sha256Hex(capped)

        return lock.withLock {
            if hash == lastSentHash || hash == lastReceivedHash {
                return nil
            }
            lastReceivedHash = hash
            if lastSentHash != hash {
                lastSentHash = nil
            }
            return capped
        }
    }

    public func clearIfMatching(hash: String) {
        lock.withLock {
            if lastSentHash == hash {
                lastSentHash = nil
            }
            if lastReceivedHash == hash {
                lastReceivedHash = nil
            }
        }
    }

    public func reset() {
        lock.withLock {
            lastSentHash = nil
            lastReceivedHash = nil
        }
    }
}
