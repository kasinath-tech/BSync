import Foundation

/// Splits UTF-8 JSON payloads into MTU-sized BLE packets with a 6-byte big-endian header:
/// [version(1B), messageId(1B), chunkIndex(2B), totalChunks(2B), payloadSlice...]
public final class BlePacketChunker: @unchecked Sendable {
    private let lock = NSLock()
    private var rollingMessageId: UInt8 = 0

    public init() {}

    public func chunk(_ payload: Data, maxAttPayload: Int) -> [Data] {
        let messageId: UInt8 = lock.withLock {
            let current = rollingMessageId
            rollingMessageId &+= 1
            return current
        }
        return chunk(payload, maxAttPayload: maxAttPayload, messageId: messageId)
    }

    public func chunk(_ payload: Data, maxAttPayload: Int, messageId: UInt8) -> [Data] {
        let maxBodySize = max(maxAttPayload - BSyncProtocol.headerSize, 1)
        if payload.isEmpty {
            return [buildPacket(messageId: messageId, chunkIndex: 0, totalChunks: 1, slice: Data())]
        }

        let totalChunks = (payload.count + maxBodySize - 1) / maxBodySize
        precondition(totalChunks <= Int(UInt16.max), "Payload exceeds maximum BLE chunk count")

        var packets: [Data] = []
        packets.reserveCapacity(totalChunks)
        var offset = payload.startIndex
        var chunkIndex = 0

        while offset < payload.endIndex {
            let end = min(offset + maxBodySize, payload.endIndex)
            let slice = payload.subdata(in: offset..<end)
            packets.append(
                buildPacket(
                    messageId: messageId,
                    chunkIndex: UInt16(chunkIndex),
                    totalChunks: UInt16(totalChunks),
                    slice: slice
                )
            )
            offset = end
            chunkIndex += 1
        }
        return packets
    }

    private func buildPacket(
        messageId: UInt8,
        chunkIndex: UInt16,
        totalChunks: UInt16,
        slice: Data
    ) -> Data {
        var packet = Data(capacity: BSyncProtocol.headerSize + slice.count)
        packet.append(BSyncProtocol.protocolVersion)
        packet.append(messageId)
        packet.append(UInt8((chunkIndex >> 8) & 0xFF))
        packet.append(UInt8(chunkIndex & 0xFF))
        packet.append(UInt8((totalChunks >> 8) & 0xFF))
        packet.append(UInt8(totalChunks & 0xFF))
        packet.append(slice)
        return packet
    }
}
