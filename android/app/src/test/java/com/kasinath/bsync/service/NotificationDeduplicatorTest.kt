package com.kasinath.bsync.service

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NotificationDeduplicatorTest {

    @Test
    fun deduplicatesSimultaneousWhatsAppGroupVariantsInEitherOrder() {
        val dedup = NotificationDeduplicator(4_000L)
        val pkg = "com.whatsapp"

        assertTrue(dedup.shouldEmit(pkg, "Dev Team", "Alice: Ship it!", 10_000L))
        assertFalse(dedup.shouldEmit(pkg, "Dev Team: Alice", "Ship it!", 10_200L))

        val dedupReverse = NotificationDeduplicator(4_000L)
        assertTrue(dedupReverse.shouldEmit(pkg, "Dev Team: Alice", "Ship it!", 20_000L))
        assertFalse(dedupReverse.shouldEmit(pkg, "Dev Team", "Alice: Ship it!", 20_200L))
    }

    @Test
    fun preservesColonsInsideMessageBodyAndAllowsAfterWindow() {
        val dedup = NotificationDeduplicator(4_000L)
        val pkg = "com.whatsapp"

        assertEquals(
            "com.whatsapp|Dev Team|Note: check PR",
            dedup.buildNormalizedKey(pkg, "Dev Team", "Alice: Note: check PR")
        )
        assertEquals(
            "com.whatsapp|Dev Team|Note: check PR",
            dedup.buildNormalizedKey(pkg, "Dev Team: Alice", "Note: check PR")
        )

        assertTrue(dedup.shouldEmit(pkg, "Dev Team", "Alice: Note: check PR", 1_000L))
        assertFalse(dedup.shouldEmit(pkg, "Dev Team: Alice", "Note: check PR", 4_999L))
        assertTrue(dedup.shouldEmit(pkg, "Dev Team: Alice", "Note: check PR", 5_000L))
    }
}
