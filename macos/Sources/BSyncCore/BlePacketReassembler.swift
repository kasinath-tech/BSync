import Foundation

/// Ephemeral in-flight BLE packet reassembler.
/// Buffers only incomplete chunked payloads in memory and immediately discards
/// all bytes once a full message is decoded or expires.
public final class BlePacketReassembler: @unchecked Sendable {
    private struct MessageBuffer {
        let totalChunks: Int
        let createdAt: Date
        var chunks: [Int: Data]
    }

    private let lock = NSLock()
    private let decoder = JSONDecoder()
    private var buffers: [UInt8: MessageBuffer] = [:]

    public init() {}

    /// Ingests a raw BLE characteristic notification packet.
    /// Returns a decoded `BSyncEvent` when all chunks for a message arrive, or `nil` otherwise.
    public func ingest(_ data: Data, now: Date = Date()) -> BSyncEvent? {
        guard data.count > BSyncProtocol.headerSize else { return nil }

        let version = data[data.startIndex]
        guard version == BSyncProtocol.protocolVersion else { return nil }

        let messageId = data[data.startIndex + 1]
        let chunkIndex = Int(UInt16(data[data.startIndex + 2]) << 8 | UInt16(data[data.startIndex + 3]))
        let totalChunks = Int(UInt16(data[data.startIndex + 4]) << 8 | UInt16(data[data.startIndex + 5]))

        guard totalChunks >= 1, chunkIndex >= 0, chunkIndex < totalChunks else {
            return nil
        }

        let payload = data.subdata(in: (data.startIndex + BSyncProtocol.headerSize)..<data.endIndex)

        let assembledData: Data? = lock.withLock {
            purgeStaleBuffersLocked(now: now)

            if totalChunks == 1 && chunkIndex == 0 {
                buffers.removeValue(forKey: messageId)
                return payload
            }

            if let existing = buffers[messageId], existing.totalChunks != totalChunks {
                buffers.removeValue(forKey: messageId)
            }

            var buffer = buffers[messageId] ?? MessageBuffer(
                totalChunks: totalChunks,
                createdAt: now,
                chunks: [:]
            )
            buffer.chunks[chunkIndex] = payload

            if buffer.chunks.count < totalChunks {
                buffers[messageId] = buffer
                return nil
            }

            var combined = Data()
            for index in 0..<totalChunks {
                guard let part = buffer.chunks[index] else {
                    buffers[messageId] = buffer
                    return nil
                }
                combined.append(part)
            }

            buffers.removeValue(forKey: messageId)
            return combined
        }

        guard let completePayload = assembledData else { return nil }
        return try? decoder.decode(BSyncEvent.self, from: completePayload)
    }

    /// Drops all incomplete in-flight chunk buffers.
    public func reset() {
        lock.withLock {
            buffers.removeAll()
        }
    }

    private func purgeStaleBuffersLocked(now: Date) {
        let cutoff = now.addingTimeInterval(-BSyncProtocol.chunkTimeoutSeconds)
        buffers = buffers.filter { $0.value.createdAt >= cutoff }
    }
}
