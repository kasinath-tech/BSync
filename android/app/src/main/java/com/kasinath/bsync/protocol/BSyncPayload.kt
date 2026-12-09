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
    val timestamp: Long,
    val token: String = ""
) {
    fun toJsonBytes(): ByteArray {
        val json = JSONObject().apply {
            put("id", id)
            put("type", type.wireValue)
            put("appName", appName)
            put("title", title)
            put("body", body)
            put("timestamp", timestamp)
            put("token", token)
        }
        return json.toString().toByteArray(Charsets.UTF_8)
    }
}
