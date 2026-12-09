package com.kasinath.bsync.protocol

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class BlePacketChunkerTest {

    @Test
    fun singleChunkWhenPayloadFitsWithinMtu() {
        val chunker = BlePacketChunker()
        val payload = """{"id":"1","type":"notification","appName":"Messages","title":"Bank","body":"OTP 123456","timestamp":1765288392000}"""
            .toByteArray(Charsets.UTF_8)

        val packets = chunker.chunkWithMessageId(payload, negotiatedMtu = 512, messageId = 7)
        assertEquals(1, packets.size)

        val packet = packets.first()
        assertEquals(BSyncProtocol.PROTOCOL_VERSION, packet[0])
        assertEquals(7.toByte(), packet[1])
        assertEquals(0, ((packet[2].toInt() and 0xFF) shl 8) or (packet[3].toInt() and 0xFF))
        assertEquals(1, ((packet[4].toInt() and 0xFF) shl 8) or (packet[5].toInt() and 0xFF))

        val body = packet.copyOfRange(BSyncProtocol.HEADER_SIZE, packet.size)
        assertArrayEquals(payload, body)
    }

    @Test
    fun multiChunkReassemblesLongOtpPayloadLosslessly() {
        val chunker = BlePacketChunker()
        val longBody = "Your OTP is 982104. ".repeat(30)
        val payload = longBody.toByteArray(Charsets.UTF_8)

        val packets = chunker.chunkWithMessageId(payload, negotiatedMtu = 23, messageId = 42)
        assertTrue(packets.size > 10)

        val reassembled = ByteArray(payload.size)
        var offset = 0
        packets.forEachIndexed { index, packet ->
            assertTrue(packet.size <= 20)
            assertEquals(42.toByte(), packet[1])
            val chunkIdx = ((packet[2].toInt() and 0xFF) shl 8) or (packet[3].toInt() and 0xFF)
            val totalChunks = ((packet[4].toInt() and 0xFF) shl 8) or (packet[5].toInt() and 0xFF)
            assertEquals(index, chunkIdx)
            assertEquals(packets.size, totalChunks)

            val slice = packet.copyOfRange(BSyncProtocol.HEADER_SIZE, packet.size)
            System.arraycopy(slice, 0, reassembled, offset, slice.size)
            offset += slice.size
        }
        assertArrayEquals(payload, reassembled)
    }
}
