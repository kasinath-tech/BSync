package com.kasinath.bsync.service

import com.kasinath.bsync.protocol.BSyncPayload
import java.util.concurrent.CopyOnWriteArraySet

/**
 * Ephemeral in-process event bus linking notification/call monitors to the BLE GATT server.
 * Zero persistence: payloads are forwarded immediately and never stored.
 */
object BSyncEventBus {
    fun interface Listener {
        fun onPayload(payload: BSyncPayload)
    }

    private val listeners = CopyOnWriteArraySet<Listener>()

    fun register(listener: Listener) {
        listeners.add(listener)
    }

    fun unregister(listener: Listener) {
        listeners.remove(listener)
    }

    fun emit(payload: BSyncPayload) {
        for (listener in listeners) {
            listener.onPayload(payload)
        }
    }
}
