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
            timestamp: 1_765_288_392_000
        )

        let packet = try makePackets(for: event, messageId: 7, maxBodyBytes: 500)
        #expect(packet.count == 1)

        let decoded = reassembler.ingest(packet[0])
        #expect(decoded == event)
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

    @Test("Single-chunk and multi-chunk battery status decoding")
    func batteryStatusDecoding() throws {
        let reassembler = BlePacketReassembler()
        let batteryJson = Data("{\"type\":\"battery\",\"level\":76,\"charging\":true}".utf8)

        let singleChunkPackets = makePackets(forJsonData: batteryJson, messageId: 11, maxBodyBytes: 500)
        #expect(singleChunkPackets.count == 1)
        #expect(
            reassembler.ingestMessage(singleChunkPackets[0]) ==
            .battery(BSyncBatteryStatus(level: 76, charging: true))
        )

        let multiChunkPackets = makePackets(forJsonData: batteryJson, messageId: 12, maxBodyBytes: 14)
        #expect(multiChunkPackets.count > 1)
        for (index, chunk) in multiChunkPackets.enumerated() {
            let decoded = reassembler.ingestMessage(chunk)
            if index < multiChunkPackets.count - 1 {
                #expect(decoded == nil)
            } else {
                #expect(decoded == .battery(BSyncBatteryStatus(level: 76, charging: true)))
            }
        }
    }

    @Test("Event message decoding via ingestMessage")
    func eventMessageViaIngestMessage() throws {
        let reassembler = BlePacketReassembler()
        let event = BSyncEvent(
            id: "notif-msg",
            type: .notification,
            appName: "Messages",
            title: "Alice",
            body: "Hello",
            timestamp: 1_765_288_410_000
        )

        let packets = try makePackets(for: event, messageId: 13, maxBodyBytes: 500)
        #expect(packets.count == 1)
        #expect(reassembler.ingestMessage(packets[0]) == .event(event))
    }

    @Test("Clipboard payload chunking, 8 KB UTF-8 capping, and loop prevention")
    func clipboardSyncProtocolAndLoopPrevention() throws {
        let reassembler = BlePacketReassembler()
        let chunker = BlePacketChunker()
        let tracker = ClipboardSyncTracker()

        // Multi-byte UTF-8 boundary check: 3000 4-byte emoji exceeds 8192 bytes.
        let oversizedEmoji = String(repeating: "🔑", count: 3000)
        let capped = ClipboardSyncHelper.capUtf8(oversizedEmoji)
        #expect(Data(capped.utf8).count == 8192)

        // Chunked 8 KB clipboard message round-trip through BlePacketChunker -> BlePacketReassembler.
        let payload = try JSONEncoder().encode(BSyncClipboardPayload(text: capped))
        let chunks = chunker.chunk(payload, maxAttPayload: 500)
        #expect(chunks.count > 1)
        var decoded: BSyncMessage?
        for chunk in chunks {
            decoded = reassembler.ingestMessage(chunk)
        }
        #expect(decoded == .clipboard(BSyncClipboardPayload(text: capped)))

        // Loop prevention: sending "hello" suppresses echo on incoming "hello".
        #expect(tracker.prepareOutgoing("hello") == "hello")
        #expect(tracker.prepareOutgoing("hello") == nil)
        #expect(tracker.acceptIncoming("hello") == nil)

        // Receiving "world" suppresses outgoing echo of "world", then allows sending "hello" again.
        #expect(tracker.acceptIncoming("world") == "world")
        #expect(tracker.acceptIncoming("world") == nil)
        #expect(tracker.prepareOutgoing("world") == nil)
        #expect(tracker.prepareOutgoing("hello") == "hello")
    }

    @Test("Clipboard zlib compression above 256B, RFC 1950 interop, and OTP detection")
    func clipboardZlibCompressionAndOtpDetection() throws {
        let shortText = "Short clip"
        let shortPayload = BSyncClipboardPayload.encoded(for: shortText)
        #expect(shortPayload.compressed == nil)
        #expect(shortPayload.decodedText() == shortText)

        let longText = String(repeating: "BSync v2.0.0 compressed clipboard test payload. ", count: 10)
        #expect(Data(longText.utf8).count == 480)

        let encodedLong = BSyncClipboardPayload.encoded(for: longText)
        #expect(encodedLong.compressed == true)
        #expect(encodedLong.decodedText() == longText)

        // Verify RFC 1950 zlib header + Adler-32 compatibility with standard zlib / Java Deflater.
        let standardZlibBase64 = "eJxzCq7MS1YoM9Iz0DNQSM7PLShKLS5OTVFIzsksSMpPLEpRKEktLlEoSKzMyU9M0VNwGlU/pNQDAPrCp4E="
        let incomingFromAndroid = BSyncClipboardPayload(text: standardZlibBase64, compressed: true)
        let packetData = try JSONEncoder().encode(incomingFromAndroid)
        let chunker = BlePacketChunker()
        let reassembler = BlePacketReassembler()
        let packets = chunker.chunk(packetData, maxAttPayload: 500)
        var decoded: BSyncMessage?
        for p in packets {
            decoded = reassembler.ingestMessage(p)
        }
        #expect(decoded == .clipboard(BSyncClipboardPayload(text: longText)))

        // OTP code pattern matching (4-8 digits, trimmed).
        #expect(ClipboardSyncHelper.isOtpCode("4829") == true)
        #expect(ClipboardSyncHelper.isOtpCode(" 482910\n") == true)
        #expect(ClipboardSyncHelper.isOtpCode("12345678") == true)
        #expect(ClipboardSyncHelper.isOtpCode("123") == false)
        #expect(ClipboardSyncHelper.isOtpCode("123456789") == false)
        #expect(ClipboardSyncHelper.isOtpCode("48a910") == false)
    }

    private func makePackets(for event: BSyncEvent, messageId: UInt8, maxBodyBytes: Int) throws -> [Data] {
        let json = try JSONEncoder().encode(event)
        return makePackets(forJsonData: json, messageId: messageId, maxBodyBytes: maxBodyBytes)
    }

    private func makePackets(forJsonData json: Data, messageId: UInt8, maxBodyBytes: Int) -> [Data] {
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
