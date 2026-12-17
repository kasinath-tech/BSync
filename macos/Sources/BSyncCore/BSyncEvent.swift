import Foundation

public enum BSyncEventType: String, Codable, Sendable {
    case notification
    case call
    case callEnded = "call_ended"
}

public struct BSyncEvent: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let type: BSyncEventType
    public let appName: String
    public let title: String
    public let body: String
    public let timestamp: Int64

    public init(
        id: String,
        type: BSyncEventType,
        appName: String,
        title: String,
        body: String,
        timestamp: Int64
    ) {
        self.id = id
        self.type = type
        self.appName = appName
        self.title = title
        self.body = body
        self.timestamp = timestamp
    }
}

public struct BSyncBatteryStatus: Codable, Sendable, Equatable {
    public let type: String
    public let level: Int
    public let charging: Bool

    public init(type: String = "battery", level: Int, charging: Bool) {
        self.type = type
        self.level = level
        self.charging = charging
    }
}

public struct BSyncClipboardPayload: Codable, Sendable, Equatable {
    public let type: String
    public let text: String
    public let compressed: Bool?

    public init(type: String = "clipboard", text: String, compressed: Bool? = nil) {
        self.type = type
        self.text = text
        self.compressed = compressed
    }

    public static func encoded(for text: String) -> BSyncClipboardPayload {
        let capped = ClipboardSyncHelper.capUtf8(text)
        let utf8Data = Data(capped.utf8)
        if utf8Data.count > BSyncProtocol.clipboardCompressionThresholdBytes,
           let compressedData = ClipboardSyncHelper.compressZlib(utf8Data) {
            return BSyncClipboardPayload(
                text: compressedData.base64EncodedString(),
                compressed: true
            )
        }
        return BSyncClipboardPayload(text: capped, compressed: nil)
    }

    public func decodedText() -> String? {
        if compressed == true {
            guard let rawBytes = Data(base64Encoded: text),
                  let decompressed = ClipboardSyncHelper.decompressZlib(rawBytes),
                  let utf8 = String(data: decompressed, encoding: .utf8) else {
                return nil
            }
            return ClipboardSyncHelper.capUtf8(utf8)
        }
        return ClipboardSyncHelper.capUtf8(text)
    }
}

public enum BSyncMessage: Sendable, Equatable {
    case event(BSyncEvent)
    case battery(BSyncBatteryStatus)
    case clipboard(BSyncClipboardPayload)
}
