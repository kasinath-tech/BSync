import Foundation

public enum BSyncProtocol {
    public static let appVersion = "2.0.0"
    public static let advertisedLocalName = "BSync"
    public static let serviceUUIDString = "B57C0001-9A4E-4D1B-8E3A-1C2D3E4F5A6B"
    public static let eventCharacteristicUUIDString = "B57C0002-9A4E-4D1B-8E3A-1C2D3E4F5A6B"
    public static let commandCharacteristicUUIDString = "B57C0003-9A4E-4D1B-8E3A-1C2D3E4F5A6B"

    public static let protocolVersion: UInt8 = 0x01
    public static let headerSize = 6
    public static let chunkTimeoutSeconds: TimeInterval = 5.0
    public static let maxClipboardBytes = 8192
    public static let clipboardCompressionThresholdBytes = 256
}
