# BSync BLE Protocol Specification (v1)

BSync uses a **strict one-way push** transport over Bluetooth Low Energy (BLE) with zero reliance on Wi-Fi, IP networking, or cloud servers.

- **BLE Peripheral / GATT Server:** Android (`com.kasinath.bsync`)
- **BLE Central / GATT Client:** macOS (`com.kasinath.bsync`)

---

## 1. GATT Profile & UUIDs

| Entity | UUID | Details |
| :--- | :--- | :--- |
| **Local Advertising Name** | — | `"BSync"` |
| **BSync Primary Service** | `B57C0001-9A4E-4D1B-8E3A-1C2D3E4F5A6B` | Advertised in primary BLE advertising payload |
| **Event Push Characteristic** | `B57C0002-9A4E-4D1B-8E3A-1C2D3E4F5A6B` | Properties: `NOTIFY \| READ`; Permissions: `READ_ENCRYPTED_MITM \| WRITE_ENCRYPTED_MITM` |
| **Command Write Characteristic** | `B57C0003-9A4E-4D1B-8E3A-1C2D3E4F5A6B` | Properties: `WRITE`; Permissions: `WRITE_ENCRYPTED_MITM` (accepts `{"command":"ring"}` or `{"type":"clipboard","text":"..."}` raw or 6-byte framed from bonded Mac) |
| **CCCD Descriptor** | `00002902-0000-1000-8000-00805f9b34fb` | Permissions: `READ_ENCRYPTED_MITM \| WRITE_ENCRYPTED_MITM` (enforces OS-level MITM encrypted BLE bonding) |

### Advertising & Discovery Strategy
- **Android Primary Advertising Packet (<= 31 bytes):**
  - Flags (`0x06`, 3 bytes)
  - Complete List of 128-bit Service UUIDs (`B57C0001-9A4E-4D1B-8E3A-1C2D3E4F5A6B`, 18 bytes)
  - Total: 21 bytes (fits within legacy 31-byte BLE advertising limit on all devices)
- **Android Scan Response Packet:**
  - Local Name (`"BSync"`). If the device name exceeds scan-response capacity, Android automatically retries scan response without the name while continuing to advertise the 128-bit Service UUID.
- **macOS Scanning & Auto-Reconnect:**
  - `CBCentralManager` continuously scans for peripherals advertising `B57C0001-9A4E-4D1B-8E3A-1C2D3E4F5A6B` (and attempts `retrievePeripherals(withIdentifiers:)` for the last paired peripheral UUID) so it silently reconnects whenever the Android device returns within Bluetooth range.

---

## 2. MTU Negotiation & Packet Chunking

### MTU Negotiation
- Default BLE ATT MTU is `23` bytes (`20` bytes ATT payload).
- Upon connection, macOS requests the maximum ATT MTU supported by the link (up to `512` bytes).
- Android tracks the negotiated MTU per connected `BluetoothDevice` via `BluetoothGattServerCallback.onMtuChanged(device, mtu)`, clamping to `[23, 512]`.
- Maximum ATT notification payload size per packet is:
  ```
  maxAttPayload = min(negotiatedMtu, 512) - 3
  ```
- Every packet carries a **6-byte header**, leaving `maxChunkBody = maxAttPayload - 6` bytes of UTF-8 JSON payload per BLE notification (up to `503` bytes/chunk at MTU `512`, or `14` bytes/chunk at fallback MTU `23`).

### Binary Packet Frame Format

All multi-byte integers are **unsigned big-endian (network byte order)**.

```
 0                   1                   2                   3
 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|  Version (1B) | MessageID (1B)|       ChunkIndex (2B)         |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|       TotalChunks (2B)        |   UTF-8 JSON Payload Slice    |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+                               +
|                              ...                              |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
```

| Offset | Size | Field | Description |
| :--- | :--- | :--- | :--- |
| `0` | 1 byte | `version` | Protocol version, fixed `0x01` |
| `1` | 1 byte | `messageId` | Rolling unsigned sequence ID (`0..255`) incremented per JSON message |
| `2..3` | 2 bytes | `chunkIndex` | Zero-based chunk index (`0 .. totalChunks - 1`), `UInt16` big-endian |
| `4..5` | 2 bytes | `totalChunks` | Total chunk count (`1 .. 65535`), `UInt16` big-endian |
| `6..N` | `>= 1` byte | `payload` | Slice of the UTF-8 encoded JSON payload |

### Transmission & Reassembly Rules
1. **Sequential GATT Notifications (Android):** Android queues all chunks in order and dispatches the next chunk only after `onNotificationSent(device, status)` fires for the previous chunk.
2. **In-Memory Reassembly (macOS):** macOS buffers incoming chunks in a temporary in-memory map keyed by `messageId`.
   - Incomplete buffers older than `5` seconds are purged automatically.
   - If `totalChunks` for an existing `messageId` changes (wrapping reuse), the old incomplete buffer is replaced immediately.
3. **Zero Persistence:** Once `receivedChunks.count == totalChunks`, macOS concatenates the slices in index order, immediately removes the entry from the reassembly map, decodes the UTF-8 JSON, and hands the event to the ephemeral popup UI.

---

## 3. JSON Payload Schema (UTF-8)

Every reassembled message is a single JSON object with the following fields:

```json
{
  "id": "0|com.google.android.apps.messaging|1042|null|10123",
  "type": "notification",
  "appName": "Messages",
  "title": "Bank Alert",
  "body": "Your one-time verification code is 482910.",
  "timestamp": 1765288392000
}
```

### Field Definitions

| Field | JSON Type | Allowed / Expected Values |
| :--- | :--- | :--- |
| `id` | `String` | Unique key (`StatusBarNotification.key` for notifications, or a call session UUID for call/call_ended pairs) |
| `type` | `String` | `"notification"`, `"call"`, or `"call_ended"` |
| `appName` | `String` | Human-readable source app name (e.g., `"Messages"`, `"WhatsApp"`, `"Gmail"`, `"Phone"`) |
| `title` | `String` | Notification title, sender name, or caller display name / `"Incoming Call"` |
| `body` | `String` | Full unredacted message body (including OTPs) or caller phone number; empty string `""` if unavailable |
| `timestamp` | `Long` (64-bit integer) | Unix epoch timestamp in milliseconds (`System.currentTimeMillis()`) |

### Event Type Semantics
- `"notification"`: Triggers an ephemeral top-right notification pop-up on macOS displaying `appName`, `title`, and full selectable `body`.
- `"call"`: Triggered on Android `CALL_STATE_RINGING`. Displays the top-center Dynamic Island incoming call pill on macOS.
- `"call_ended"`: Triggered on Android when transitioning from ringing to `CALL_STATE_OFFHOOK` or `CALL_STATE_IDLE`. Immediately dismisses the active incoming call pill on macOS.
- `"battery"`: Sent with `{"type":"battery","level":<Int>,"charging":<Bool>}` on battery change and immediately upon Mac subscription. Updates the live phone battery indicator in the macOS window.
- `"clipboard"`: Bidirectional plain-text clipboard sync (`{"type":"clipboard","text":"..."}`, UTF-8 capped at 8 KB, SHA-256 deduplicated to prevent sync loops). Payloads exceeding `256` UTF-8 bytes are `zlib`-compressed and base64-encoded with `"compressed": true`. Sent from Android over the Event Push characteristic and from macOS over the Command Write characteristic.
