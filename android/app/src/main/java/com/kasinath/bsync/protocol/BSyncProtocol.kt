package com.kasinath.bsync.protocol

import java.util.UUID

object BSyncProtocol {
    const val APP_VERSION = "2.0.0"
    const val ADVERTISED_LOCAL_NAME = "BSync"

    val SERVICE_UUID: UUID = UUID.fromString("B57C0001-9A4E-4D1B-8E3A-1C2D3E4F5A6B")
    val EVENT_CHARACTERISTIC_UUID: UUID = UUID.fromString("B57C0002-9A4E-4D1B-8E3A-1C2D3E4F5A6B")
    val COMMAND_CHARACTERISTIC_UUID: UUID = UUID.fromString("B57C0003-9A4E-4D1B-8E3A-1C2D3E4F5A6B")
    val CCCD_UUID: UUID = UUID.fromString("00002902-0000-1000-8000-00805F9B34FB")

    const val PROTOCOL_VERSION: Byte = 0x01
    const val HEADER_SIZE = 6
    const val ATT_OVERHEAD = 3
    const val DEFAULT_MTU = 23
    const val MAX_MTU = 512
    const val CHUNK_TIMEOUT_MS = 5_000L
    const val MAX_CLIPBOARD_BYTES = 8192
    const val CLIPBOARD_COMPRESSION_THRESHOLD_BYTES = 256
}
