package com.kasinath.bsync.protocol

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class BSyncBatteryAndCommandTest {

    @Test
    fun batteryPayloadFormatsExactJsonAndClampsRange() {
        val normal = BSyncBatteryPayload(level = 76, charging = true)
        assertEquals(
            """{"type":"battery","level":76,"charging":true}""",
            normal.toJsonBytes().toString(Charsets.UTF_8)
        )

        val clampedHigh = BSyncBatteryPayload(level = 140, charging = false)
        assertEquals(
            """{"type":"battery","level":100,"charging":false}""",
            clampedHigh.toJsonBytes().toString(Charsets.UTF_8)
        )

        val clampedLow = BSyncBatteryPayload(level = -5, charging = false)
        assertEquals(
            """{"type":"battery","level":0,"charging":false}""",
            clampedLow.toJsonBytes().toString(Charsets.UTF_8)
        )
    }

    @Test
    fun commandParserExtractsRingCommandAndRejectsInvalidPayloads() {
        assertEquals(
            BSyncCommandParser.COMMAND_RING,
            BSyncCommandParser.parseCommand("""{"command":"ring"}""".toByteArray(Charsets.UTF_8))
        )
        assertEquals(
            BSyncCommandParser.COMMAND_RING,
            BSyncCommandParser.parseCommand(""" { "command" : "ring" } """.toByteArray(Charsets.UTF_8))
        )
        assertNull(BSyncCommandParser.parseCommand(null))
        assertNull(BSyncCommandParser.parseCommand(ByteArray(0)))
        assertNull(BSyncCommandParser.parseCommand("not-json".toByteArray(Charsets.UTF_8)))
        assertNull(BSyncCommandParser.parseCommand("""{"type":"battery"}""".toByteArray(Charsets.UTF_8)))
    }
}
