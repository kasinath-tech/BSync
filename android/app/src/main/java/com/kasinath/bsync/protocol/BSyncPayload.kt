package com.kasinath.bsync.protocol

import org.json.JSONObject
import java.util.Base64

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

data class BSyncClipboardPayload(
    val text: String
) {
    fun toJsonBytes(): ByteArray {
        val capped = ClipboardSyncHelper.capUtf8(text)
        val utf8Bytes = capped.toByteArray(Charsets.UTF_8)
        if (utf8Bytes.size > BSyncProtocol.CLIPBOARD_COMPRESSION_THRESHOLD_BYTES) {
            val compressed = ClipboardSyncHelper.compressZlib(utf8Bytes)
            if (compressed != null) {
                val base64 = Base64.getEncoder().encodeToString(compressed)
                return """{"type":"clipboard","text":"${escapeJsonString(base64)}","compressed":true}"""
                    .toByteArray(Charsets.UTF_8)
            }
        }
        return """{"type":"clipboard","text":"${escapeJsonString(capped)}"}"""
            .toByteArray(Charsets.UTF_8)
    }

    companion object {
        fun escapeJsonString(input: String): String {
            val sb = StringBuilder(input.length + 16)
            for (ch in input) {
                when (ch) {
                    '\\' -> sb.append("\\\\")
                    '"' -> sb.append("\\\"")
                    '\b' -> sb.append("\\b")
                    '\u000C' -> sb.append("\\f")
                    '\n' -> sb.append("\\n")
                    '\r' -> sb.append("\\r")
                    '\t' -> sb.append("\\t")
                    else -> {
                        if (ch.code < 0x20) {
                            sb.append("\\u%04x".format(ch.code))
                        } else {
                            sb.append(ch)
                        }
                    }
                }
            }
            return sb.toString()
        }
    }
}

sealed interface IncomingCommand {
    data object Ring : IncomingCommand
    data class Clipboard(val text: String) : IncomingCommand
}

object BSyncCommandParser {
    private val COMMAND_FIELD_REGEX = Regex(""""command"\s*:\s*"([^"\\]+)"""")
    private val TYPE_FIELD_REGEX = Regex(""""type"\s*:\s*"([^"\\]+)"""")
    const val COMMAND_RING = "ring"
    const val TYPE_CLIPBOARD = "clipboard"

    fun parseCommand(rawBytes: ByteArray?): String? {
        if (rawBytes == null || rawBytes.isEmpty()) return null
        val text = rawBytes.toString(Charsets.UTF_8).trim()
        if (!text.startsWith("{") || !text.endsWith("}")) return null
        return COMMAND_FIELD_REGEX.find(text)?.groupValues?.getOrNull(1)
    }

    fun parseIncoming(rawBytes: ByteArray?): IncomingCommand? {
        if (rawBytes == null || rawBytes.isEmpty()) return null
        val jsonText = rawBytes.toString(Charsets.UTF_8).trim()
        if (!jsonText.startsWith("{") || !jsonText.endsWith("}")) return null

        if (COMMAND_FIELD_REGEX.find(jsonText)?.groupValues?.getOrNull(1) == COMMAND_RING) {
            return IncomingCommand.Ring
        }

        if (TYPE_FIELD_REGEX.find(jsonText)?.groupValues?.getOrNull(1) == TYPE_CLIPBOARD) {
            val extracted = extractJsonStringField(jsonText, "text") ?: return null
            val isCompressed = extractJsonBooleanField(jsonText, "compressed")
            val decodedText = if (isCompressed) {
                val compressedBytes = runCatching {
                    Base64.getDecoder().decode(extracted)
                }.getOrNull() ?: return null
                val decompressed = ClipboardSyncHelper.decompressZlib(compressedBytes) ?: return null
                ClipboardSyncHelper.capUtf8(decompressed.toString(Charsets.UTF_8))
            } else {
                ClipboardSyncHelper.capUtf8(extracted)
            }
            return IncomingCommand.Clipboard(decodedText)
        }
        return null
    }

    internal fun extractJsonBooleanField(jsonText: String, key: String): Boolean {
        val boolPattern = Regex(""""${Regex.escape(key)}"\s*:\s*(true|false)""")
        return boolPattern.find(jsonText)?.groupValues?.getOrNull(1) == "true"
    }

    internal fun extractJsonStringField(jsonText: String, key: String): String? {
        val keyPattern = Regex(""""${Regex.escape(key)}"\s*:\s*"""")
        val match = keyPattern.find(jsonText) ?: return null
        var index = match.range.last + 1
        val sb = StringBuilder()
        while (index < jsonText.length) {
            val ch = jsonText[index]
            if (ch == '"') {
                return sb.toString()
            }
            if (ch == '\\') {
                index++
                if (index >= jsonText.length) return null
                when (val escaped = jsonText[index]) {
                    '"' -> sb.append('"')
                    '\\' -> sb.append('\\')
                    '/' -> sb.append('/')
                    'b' -> sb.append('\b')
                    'f' -> sb.append('\u000C')
                    'n' -> sb.append('\n')
                    'r' -> sb.append('\r')
                    't' -> sb.append('\t')
                    'u' -> {
                        if (index + 4 >= jsonText.length) return null
                        val hex = jsonText.substring(index + 1, index + 5)
                        val code = hex.toIntOrNull(16) ?: return null
                        sb.append(code.toChar())
                        index += 4
                    }
                    else -> sb.append(escaped)
                }
            } else {
                sb.append(ch)
            }
            index++
        }
        return null
    }
}
