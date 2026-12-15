package com.kasinath.bsync.protocol

import org.json.JSONObject

enum class BSyncEventType(val wireValue: String) {
    NOTIFICATION("notification"),
    CALL("call"),
    CALL_ENDED("call_ended")
}

data class BSyncPayload(
    val id: String,
    val type: BSyncEventType,
    val appName: String,
    val title: String,
    val body: String,
    val timestamp: Long
) {
    fun toJsonBytes(): ByteArray {
        val json = JSONObject().apply {
            put("id", id)
            put("type", type.wireValue)
            put("appName", appName)
            put("title", title)
            put("body", body)
            put("timestamp", timestamp)
        }
        return json.toString().toByteArray(Charsets.UTF_8)
    }
}

data class BSyncBatteryPayload(
    val level: Int,
    val charging: Boolean
) {
    fun toJsonBytes(): ByteArray {
        val clampedLevel = level.coerceIn(0, 100)
        return """{"type":"battery","level":$clampedLevel,"charging":$charging}"""
            .toByteArray(Charsets.UTF_8)
    }
}

object BSyncCommandParser {
    private val COMMAND_FIELD_REGEX = Regex(""""command"\s*:\s*"([^"\\]+)"""")
    const val COMMAND_RING = "ring"

    fun parseCommand(rawBytes: ByteArray?): String? {
        if (rawBytes == null || rawBytes.isEmpty()) return null
        val text = rawBytes.toString(Charsets.UTF_8).trim()
        if (!text.startsWith("{") || !text.endsWith("}")) return null
        return COMMAND_FIELD_REGEX.find(text)?.groupValues?.getOrNull(1)
    }
}
