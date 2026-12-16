package com.kasinath.bsync.protocol

/**
 * Ephemeral in-flight BLE packet reassembler for incoming chunked GATT writes.
 * Buffers incomplete chunked payloads in memory and discards bytes on completion or timeout.
 */
class BlePacketReassembler {
    private data class MessageBuffer(
        val totalChunks: Int,
        val createdAtMs: Long,
        val chunks: MutableMap<Int, ByteArray> = HashMap()
    )

    private val lock = Any()
    private val buffers = HashMap<Int, MessageBuffer>()

    fun ingest(data: ByteArray, nowMs: Long = System.currentTimeMillis()): ByteArray? {
        if (data.size <= BSyncProtocol.HEADER_SIZE) return null
        if (data[0] != BSyncProtocol.PROTOCOL_VERSION) return null

        val messageId = data[1].toInt() and 0xFF
        val chunkIndex = ((data[2].toInt() and 0xFF) shl 8) or (data[3].toInt() and 0xFF)
        val totalChunks = ((data[4].toInt() and 0xFF) shl 8) or (data[5].toInt() and 0xFF)

        if (totalChunks < 1 || chunkIndex < 0 || chunkIndex >= totalChunks) return null

        val slice = data.copyOfRange(BSyncProtocol.HEADER_SIZE, data.size)

        synchronized(lock) {
            purgeStaleBuffersLocked(nowMs)

            if (totalChunks == 1 && chunkIndex == 0) {
                buffers.remove(messageId)
                return slice
            }

            val existing = buffers[messageId]
            if (existing != null && existing.totalChunks != totalChunks) {
                buffers.remove(messageId)
            }

            val buffer = buffers.getOrPut(messageId) {
                MessageBuffer(totalChunks = totalChunks, createdAtMs = nowMs)
            }
            buffer.chunks[chunkIndex] = slice

            if (buffer.chunks.size < totalChunks) {
                return null
            }

            var totalSize = 0
            for (index in 0 until totalChunks) {
                val part = buffer.chunks[index] ?: return null
                totalSize += part.size
            }

            val combined = ByteArray(totalSize)
            var offset = 0
            for (index in 0 until totalChunks) {
                val part = buffer.chunks.getValue(index)
                System.arraycopy(part, 0, combined, offset, part.size)
                offset += part.size
            }

            buffers.remove(messageId)
            return combined
        }
    }

    fun reset() {
        synchronized(lock) {
            buffers.clear()
        }
    }

    private fun purgeStaleBuffersLocked(nowMs: Long) {
        val cutoff = nowMs - BSyncProtocol.CHUNK_TIMEOUT_MS
        val iterator = buffers.entries.iterator()
        while (iterator.hasNext()) {
            if (iterator.next().value.createdAtMs < cutoff) {
                iterator.remove()
            }
        }
    }
}
