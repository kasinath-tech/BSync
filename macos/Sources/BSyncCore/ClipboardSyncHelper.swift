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

    public func reset() {
        lock.withLock {
            lastSentHash = nil
            lastReceivedHash = nil
        }
    }
}
