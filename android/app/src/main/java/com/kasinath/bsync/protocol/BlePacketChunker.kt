package com.kasinath.bsync.protocol

import java.util.concurrent.atomic.AtomicInteger

/**
 * Splits UTF-8 JSON payloads into MTU-sized BLE packets with a 6-byte big-endian header:
 * [version(1B), messageId(1B), chunkIndex(2B), totalChunks(2B), payloadSlice...]
 */
class BlePacketChunker {
    private val rollingMessageId = AtomicInteger(0)

    fun chunk(payloadBytes: ByteArray, negotiatedMtu: Int): List<ByteArray> {
        val messageId = (rollingMessageId.getAndIncrement() and 0xFF).toByte()
        return chunkWithMessageId(payloadBytes, negotiatedMtu, messageId)
    }

    internal fun chunkWithMessageId(
        payloadBytes: ByteArray,
        negotiatedMtu: Int,
        messageId: Byte
    ): List<ByteArray> {
        val effectiveMtu = negotiatedMtu.coerceIn(BSyncProtocol.DEFAULT_MTU, BSyncProtocol.MAX_MTU)
        val maxBodySize = (effectiveMtu - BSyncProtocol.ATT_OVERHEAD - BSyncProtocol.HEADER_SIZE)
            .coerceAtLeast(1)

        if (payloadBytes.isEmpty()) {
            return listOf(buildPacket(messageId, 0, 1, ByteArray(0)))
        }

        val totalChunks = (payloadBytes.size + maxBodySize - 1) / maxBodySize
        require(totalChunks <= 0xFFFF) { "Payload exceeds maximum BLE chunk count ($totalChunks)" }

        val packets = ArrayList<ByteArray>(totalChunks)
        var offset = 0
        var chunkIndex = 0
        while (offset < payloadBytes.size) {
            val end = minOf(offset + maxBodySize, payloadBytes.size)
            val slice = payloadBytes.copyOfRange(offset, end)
            packets.add(buildPacket(messageId, chunkIndex, totalChunks, slice))
            offset = end
            chunkIndex++
        }
        return packets
    }

    private fun buildPacket(
        messageId: Byte,
        chunkIndex: Int,
        totalChunks: Int,
        slice: ByteArray
    ): ByteArray {
        val packet = ByteArray(BSyncProtocol.HEADER_SIZE + slice.size)
        packet[0] = BSyncProtocol.PROTOCOL_VERSION
        packet[1] = messageId
        packet[2] = ((chunkIndex ushr 8) and 0xFF).toByte()
        packet[3] = (chunkIndex and 0xFF).toByte()
        packet[4] = ((totalChunks ushr 8) and 0xFF).toByte()
        packet[5] = (totalChunks and 0xFF).toByte()
        if (slice.isNotEmpty()) {
            System.arraycopy(slice, 0, packet, BSyncProtocol.HEADER_SIZE, slice.size)
        }
        return packet
    }
}
