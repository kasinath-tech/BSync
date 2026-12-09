import BSyncCore
import Foundation
import Testing

@Suite("BlePacketReassembler Tests")
struct BlePacketReassemblerTests {
    @Test("Single-chunk notification reassembly")
    func singleChunkReassembly() throws {
        let reassembler = BlePacketReassembler()
        let event = BSyncEvent(
            id: "notif-1",
            type: .notification,
            appName: "Messages",
            title: "Bank",
            body: "Your OTP is 839201.",
            timestamp: 1_765_288_392_000,
            token: "482910"
        )

        let packet = try makePackets(for: event, messageId: 7, maxBodyBytes: 500)
        #expect(packet.count == 1)

        let decoded = reassembler.ingest(packet[0])
        #expect(decoded == event)
        #expect(decoded?.token == "482910")
    }

    @Test("Multi-chunk out-of-order reassembly for long OTP body")
    func multiChunkOutOfOrderReassembly() throws {
        let reassembler = BlePacketReassembler()
        let longBody = String(repeating: "Verification code 492817 for your account. ", count: 15)
        let event = BSyncEvent(
            id: "notif-long",
            type: .notification,
            appName: "Gmail",
            title: "Security Alert",
            body: longBody,
            timestamp: 1_765_288_399_000
        )

        let packets = try makePackets(for: event, messageId: 42, maxBodyBytes: 14)
        #expect(packets.count > 10)

        let reversed = Array(packets.reversed())
        for (index, chunk) in reversed.enumerated() {
            let result = reassembler.ingest(chunk)
            if index < reversed.count - 1 {
                #expect(result == nil)
            } else {
                #expect(result == event)
            }
        }
    }

    @Test("Stale incomplete buffers expire after timeout")
    func staleIncompleteBufferExpires() throws {
        let reassembler = BlePacketReassembler()
        let event = BSyncEvent(
            id: "call-1",
            type: .call,
            appName: "Phone",
            title: "Alice",
            body: "+1 555 0100",
            timestamp: 1_765_288_400_000
        )

        let packets = try makePackets(for: event, messageId: 9, maxBodyBytes: 20)
        #expect(packets.count > 1)

        let t0 = Date(timeIntervalSince1970: 1000)
        #expect(reassembler.ingest(packets[0], now: t0) == nil)

        let tExpired = t0.addingTimeInterval(6.0)
        for chunk in packets.dropFirst() {
            #expect(reassembler.ingest(chunk, now: tExpired) == nil)
        }
    }

    private func makePackets(for event: BSyncEvent, messageId: UInt8, maxBodyBytes: Int) throws -> [Data] {
        let json = try JSONEncoder().encode(event)
        var slices: [Data] = []
        var offset = 0
        while offset < json.count {
            let end = min(offset + maxBodyBytes, json.count)
            slices.append(json.subdata(in: offset..<end))
            offset = end
        }

        let total = UInt16(slices.count)
        return slices.enumerated().map { idx, slice in
            var packet = Data()
            packet.append(BSyncProtocol.protocolVersion)
            packet.append(messageId)
            let chunkIndex = UInt16(idx)
            packet.append(UInt8((chunkIndex >> 8) & 0xFF))
            packet.append(UInt8(chunkIndex & 0xFF))
            packet.append(UInt8((total >> 8) & 0xFF))
            packet.append(UInt8(total & 0xFF))
            packet.append(slice)
            return packet
        }
    }
}
