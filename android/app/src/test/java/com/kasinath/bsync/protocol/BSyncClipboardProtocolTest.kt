package com.kasinath.bsync.protocol

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BSyncClipboardProtocolTest {

    @Test
    fun utf8CapPreservesEmojiSurrogateBoundariesAt8Kb() {
        val oversized = "🔑".repeat(3000)
        val capped = ClipboardSyncHelper.capUtf8(oversized)
        assertEquals(BSyncProtocol.MAX_CLIPBOARD_BYTES, capped.toByteArray(Charsets.UTF_8).size)
        assertEquals(2048, capped.codePointCount(0, capped.length))
    }

    @Test
    fun clipboardPayloadRoundTripsThroughChunkerReassemblerAndParser() {
        val original = "OTP: \"482910\"\nLine 2 \\ path\t🔑"
        val jsonBytes = BSyncClipboardPayload(original).toJsonBytes()
        assertFalse(jsonBytes.toString(Charsets.UTF_8).contains(""""compressed":true"""))

        val chunker = BlePacketChunker()
        val reassembler = BlePacketReassembler()

        val chunks = chunker.chunkWithMessageId(jsonBytes, negotiatedMtu = 23, messageId = 9)
        assertTrue(chunks.size > 1)

        var assembled: ByteArray? = null
        for (chunk in chunks) {
            assembled = reassembler.ingest(chunk)
        }

        val parsed = BSyncCommandParser.parseIncoming(assembled)
        assertEquals(IncomingCommand.Clipboard(original), parsed)
    }

    @Test
    fun longClipboardPayloadCompressesWithZlibAndDecompressesLosslessly() {
        val longText = "BSync v2.0.0 compressed clipboard test payload. ".repeat(10)
        val jsonBytes = BSyncClipboardPayload(longText).toJsonBytes()
        val jsonString = jsonBytes.toString(Charsets.UTF_8)
        assertTrue(jsonString.contains(""""compressed":true"""))
        assertTrue(jsonBytes.size < longText.toByteArray(Charsets.UTF_8).size)

        val chunker = BlePacketChunker()
        val reassembler = BlePacketReassembler()
        val chunks = chunker.chunkWithMessageId(jsonBytes, negotiatedMtu = 512, messageId = 15)
        assertEquals(1, chunks.size)

        val assembled = reassembler.ingest(chunks.first())
        val parsed = BSyncCommandParser.parseIncoming(assembled)
        assertEquals(IncomingCommand.Clipboard(longText), parsed)
    }

    @Test
    fun otpPatternDetectsFourToEightDigitCodesOnly() {
        assertTrue(ClipboardSyncHelper.isOtpCode("4829"))
        assertTrue(ClipboardSyncHelper.isOtpCode(" 482910 \n"))
        assertTrue(ClipboardSyncHelper.isOtpCode("12345678"))
        assertFalse(ClipboardSyncHelper.isOtpCode("123"))
        assertFalse(ClipboardSyncHelper.isOtpCode("123456789"))
        assertFalse(ClipboardSyncHelper.isOtpCode("48a910"))
        assertFalse(ClipboardSyncHelper.isOtpCode(""))
    }

    @Test
    fun clipboardTrackerPreventsPingPongLoops() {
        val tracker = ClipboardSyncTracker()

        assertEquals("alpha", tracker.prepareOutgoing("alpha"))
        assertNull(tracker.prepareOutgoing("alpha"))
        assertNull(tracker.acceptIncoming("alpha"))

        assertEquals("beta", tracker.acceptIncoming("beta"))
        assertNull(tracker.acceptIncoming("beta"))
        assertNull(tracker.prepareOutgoing("beta"))

        // Forced manual send still pushes even if unchanged.
        assertEquals("beta", tracker.prepareOutgoing("beta", force = true))
    }
}
