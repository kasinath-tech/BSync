# BSync

**BSync** (*Basic Sync*) is a pure-black, zero-cloud **Bluetooth Low Energy (BLE)** bridge that mirrors all Android notifications (including unredacted OTP codes) and dynamic incoming call banners to macOS—with zero reliance on Wi-Fi, IP networking, or external servers.

---

## Key Features

- **100% BLE Transport:** Strict one-way push from Android (`BluetoothGattServer`) to macOS (`CBCentralManager`) over Bluetooth Low Energy. Works completely offline, off Wi-Fi, and on mobile data.
- **Pure OLED Black Design:** Minimal monochrome `#000000` / `#FFFFFF` / `#8E8E93` UI on both Android and macOS with zero bright or pastel colors.
- **Stealth macOS Background Execution:** Runs with `LSUIElement = true`—no Dock icon and no Menu Bar clutter. Closing the pairing window hides it while keeping the BLE listener active.
- **Ephemeral Pop-ups with Zero History:** Notifications and call events are never stored in memory, SQLite, `UserDefaults`, or files. Once dismissed, payloads are discarded immediately.
  - **Dynamic Call Pill:** Top-center floating pill for incoming calls that automatically disappears when answered or missed (`call_ended`).
  - **Unredacted OTP Cards:** Top-right stacked cards displaying full, selectable/copyable message bodies (`EXTRA_BIG_TEXT` + `RECEIVE_SENSITIVE_NOTIFICATIONS`).
- **Automatic Reboot & Wake Recovery:** Starts automatically at boot/login on both Android (`BootReceiver` + `BluetoothStateReceiver`) and macOS (`SMAppService.mainApp`), silently reconnecting whenever your phone comes back in Bluetooth range.

---

## Download & Install (For End Users)

Download the latest installers directly from the [GitHub Releases](https://github.com/kasinath-tech/BSync/releases) page:

- **Android:** `BSync-android.apk` (Android 10+ / API 29+)
- **macOS:** `BSync-macOS.dmg` (macOS 14 Sonoma+ / Apple Silicon & Intel)

### 1. macOS Installation

#### Option 1: Install via Homebrew (Recommended — No Gatekeeper Warning)
Homebrew automatically clears quarantine attributes on install, avoiding any macOS Gatekeeper warning:
```bash
brew tap kasinath-tech/tap
brew install --cask kasinath-tech/tap/bsync
```

#### Option 2: Manual Download (`BSync-macOS.dmg`)
1. Download `BSync-macOS.dmg` from [GitHub Releases](https://github.com/kasinath-tech/BSync/releases), open it, and drag **BSync.app** into **Applications**.
2. Because open-source builds are ad-hoc signed, bypass macOS Gatekeeper once on first launch:
   - **Option A:** Right-click (or Control-click) **BSync.app** in Applications → **Open** → **Open**.
   - **Option B:** Run in Terminal:
     ```bash
     xattr -cr /Applications/BSync.app
     ```

After installing (via either option), open **BSync**, grant **Bluetooth** access when prompted, and leave **Launch at Login** enabled for silent background startup on reboot.

### 2. Install & Configure on Android (`BSync-android.apk`)
1. Install `BSync-android.apk` on your Android phone and open **BSync**.
2. Tap each card in the five-item checklist to grant permissions:
   - **Notification Listener Access:** Enables full notification & OTP forwarding.
     - *Sideloaded APK Note (Android 13–15 / HyperOS):* If **BSync** is grayed out under *Notification access* with *"Restricted setting"*, open **Settings → Apps → Manage apps → BSync → ⋮ (or bottom menu) → Allow restricted settings**, authenticate, and return to enable Notification Listener Access.
   - **Bluetooth Advertise & Connect:** Allows BSync to advertise its BLE GATT service.
   - **Read Phone State:** Enables instant incoming call ringing & call-ended dismissal.
   - **Battery Optimization Exemption:** Prevents Android from killing the background service.
   - **Background Auto-Start (HyperOS):** On **POCO / Xiaomi / HyperOS**, tap this card once to enable **Auto-Start** so `BootReceiver` can launch BSync automatically after a reboot (falls back to App Info on standard Android).
3. On HyperOS, also set **Battery saver → No restrictions** and lock **BSync** in the Recents switcher.

### 3. Pair Android & macOS
1. Ensure Bluetooth is turned on on both devices and **BLE Mirroring** is switched **ON** on Android (`Advertising over BLE`).
2. Open **BSync** on macOS (via Spotlight or Applications), select **BSync** under **Nearby BSync Devices**, and click **Connect**.
3. Accept the native Bluetooth pairing confirmation on both devices. Android's badge will update to `Connected to Mac`.
4. Close the macOS window (`Cmd+W`)—BSync stays running silently in the background. Relaunch **BSync** from Spotlight anytime to reopen the status window.

---

## Architecture & BLE Protocol Summary

- [`/android`](android): Kotlin + Jetpack Compose app (`com.kasinath.bsync`) running a `BluetoothGattServer` + `BluetoothLeAdvertiser` inside a `connectedDevice` foreground service (`BSyncForegroundService`), paired with `BSyncNotificationListener`, `CallStateMonitor`, `BootReceiver`, and `BluetoothStateReceiver`.
- [`/macos`](macos): Swift + SwiftUI app (`com.kasinath.bsync`) running `CBCentralManager`, ephemeral chunk reassembly (`BlePacketReassembler`), `SMAppService.mainApp`, and non-activating floating `NSPanel` overlays (`DynamicCallView` & `NotificationPopupView`).
- [`/docs/PROTOCOL.md`](docs/PROTOCOL.md): Full specification of the custom 128-bit GATT Service/Characteristic UUIDs, ATT MTU negotiation (up to 512 bytes), 6-byte binary chunking header, and UTF-8 JSON schema.

---

## Building from Source

### Android (`/android`)
Requires JDK 17 and Android SDK 35 (or Android Studio Ladybug+):
```bash
cd android
./gradlew assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
```
*(If `android/gradle/wrapper/gradle-wrapper.jar` is not present yet in a fresh clone, open `/android` in Android Studio once or run `gradle wrapper --gradle-version 8.10.2` inside `android/`.)*

### macOS (`/macos`)
Requires macOS 14+ and Xcode / Swift 5.10+:
```bash
# Run unit tests
cd macos && swift test

# Build BSync.app and dist/BSync-macOS.dmg (pass --install to copy to /Applications)
cd ..
./scripts/package-macos.sh
```

---

## License

Released under the [MIT License](LICENSE) © 2026 Kasinath K S (`kasinath-tech`).
