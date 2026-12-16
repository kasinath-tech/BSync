package com.kasinath.bsync.ui

import android.content.ClipboardManager
import android.content.Context
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.BatteryChargingFull
import androidx.compose.material.icons.rounded.Bluetooth
import androidx.compose.material.icons.rounded.Call
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.NotificationsActive
import androidx.compose.material.icons.rounded.NotificationsNone
import androidx.compose.material.icons.rounded.PowerSettingsNew
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.kasinath.bsync.ble.BleServerStatus
import com.kasinath.bsync.ui.theme.BSyncColors
import com.kasinath.bsync.ui.theme.BSyncTheme

class MainActivity : ComponentActivity() {
    private val mainViewModel: MainViewModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.dark(android.graphics.Color.BLACK),
            navigationBarStyle = SystemBarStyle.dark(android.graphics.Color.BLACK)
        )
        setContent {
            BSyncTheme {
                BSyncScreen(
                    viewModel = mainViewModel,
                    onSendClipboard = {
                        mainViewModel.sendClipboardNow(readPrimaryClipboardText())
                    }
                )
            }
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) {
            mainViewModel.sendClipboardFromFocus(readPrimaryClipboardText())
        }
    }

    private fun readPrimaryClipboardText(): String? {
        val clipboardManager = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return null
        val clip = clipboardManager.primaryClip ?: return null
        if (clip.itemCount == 0) return null
        return clip.getItemAt(0).coerceToText(this)?.toString()
    }
}

@Composable
private fun BSyncScreen(
    viewModel: MainViewModel,
    onSendClipboard: () -> Unit
) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val uiState by viewModel.uiState.collectAsStateWithLifecycle()

    DisposableEffect(lifecycleOwner) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) {
                viewModel.refreshAll()
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }

    val bluetoothLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestMultiplePermissions()
    ) {
        viewModel.refreshAll()
    }

    val phoneLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestMultiplePermissions()
    ) {
        viewModel.refreshAll()
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(BSyncColors.Background)
            .safeDrawingPadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 20.dp, vertical = 24.dp),
        verticalArrangement = Arrangement.spacedBy(20.dp)
    ) {
        HeaderSection(
            badgeText = uiState.statusBadgeText,
            isActive = uiState.syncEnabled &&
                !uiState.isBluetoothOff &&
                (uiState.bleStatus.status == BleServerStatus.CONNECTED ||
                    uiState.bleStatus.status == BleServerStatus.ADVERTISING),
            isDimmed = uiState.isBluetoothOff
        )

        if (uiState.isRinging) {
            StopRingingCard(onStopRinging = { viewModel.stopRinging() })
        }

        MasterToggleCard(
            enabled = uiState.syncEnabled,
            isBluetoothOff = uiState.isBluetoothOff,
            onToggle = { enabled ->
                if (enabled && !uiState.permissions.bluetoothPermissionsGranted) {
                    bluetoothLauncher.launch(PermissionHelper.requiredBluetoothPermissions())
                }
                viewModel.setSyncEnabled(enabled)
            }
        )

        ClipboardSyncCard(
            enabled = uiState.clipboardSyncEnabled,
            canSend = !uiState.isBluetoothOff &&
                uiState.syncEnabled &&
                uiState.bleStatus.status == BleServerStatus.CONNECTED,
            feedbackText = uiState.clipboardSendFeedback,
            onToggle = { enabled -> viewModel.setClipboardSyncEnabled(enabled) },
            onSendClipboard = onSendClipboard
        )

        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(
                text = "PERMISSIONS",
                color = BSyncColors.SecondaryText,
                fontSize = 11.sp,
                fontWeight = FontWeight.SemiBold,
                letterSpacing = 1.1.sp,
                modifier = Modifier.padding(horizontal = 4.dp)
            )

            PermissionChecklistCard(
                icon = Icons.Rounded.NotificationsNone,
                title = "Notification Listener Access",
                subtitle = "Reads all notifications including full OTP messages",
                granted = uiState.permissions.notificationListenerGranted,
                onClick = { PermissionHelper.openNotificationListenerSettings(context) }
            )

            PermissionChecklistCard(
                icon = Icons.Rounded.Bluetooth,
                title = "Bluetooth Advertise & Connect",
                subtitle = "Broadcasts BSync GATT service over BLE",
                granted = uiState.permissions.bluetoothPermissionsGranted,
                onClick = {
                    if (!uiState.permissions.bluetoothPermissionsGranted) {
                        bluetoothLauncher.launch(PermissionHelper.requiredBluetoothPermissions())
                    } else {
                        PermissionHelper.openAppSettings(context)
                    }
                }
            )

            PermissionChecklistCard(
                icon = Icons.Rounded.Call,
                title = "Read Phone State",
                subtitle = "Detects incoming call ringing and call ended events",
                granted = uiState.permissions.phoneStateGranted,
                onClick = {
                    if (!uiState.permissions.phoneStateGranted) {
                        phoneLauncher.launch(PermissionHelper.requiredPhonePermissions())
                    } else {
                        PermissionHelper.openAppSettings(context)
                    }
                }
            )

            PermissionChecklistCard(
                icon = Icons.Rounded.BatteryChargingFull,
                title = "Battery Optimization Exemption",
                subtitle = "Keeps the BLE service alive in the background",
                granted = uiState.permissions.batteryOptimizationExempt,
                onClick = { PermissionHelper.openBatteryOptimizationSettings(context) }
            )

            PermissionChecklistCard(
                icon = Icons.Rounded.PowerSettingsNew,
                title = "Background Auto-Start (HyperOS)",
                subtitle = "Allows automatic launch on phone reboot",
                granted = null,
                onClick = { PermissionHelper.openHyperOsAutoStartSettings(context) }
            )
        }

        Spacer(modifier = Modifier.weight(1f, fill = false))

        Text(
            text = "Strict one-way BLE push. Zero cloud servers, zero Wi-Fi, and zero notification history stored.",
            color = BSyncColors.SecondaryText,
            fontSize = 12.sp,
            lineHeight = 17.sp,
            modifier = Modifier.padding(horizontal = 4.dp)
        )
    }
}

@Composable
private fun HeaderSection(badgeText: String, isActive: Boolean, isDimmed: Boolean = false) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            text = "BSync",
            color = BSyncColors.PrimaryText,
            fontSize = 28.sp,
            fontWeight = FontWeight.Bold,
            letterSpacing = (-0.5).sp
        )

        Surface(
            color = BSyncColors.Surface,
            shape = RoundedCornerShape(999.dp),
            border = BorderStroke(1.dp, BSyncColors.CardBorder),
            modifier = Modifier.alpha(if (isDimmed) 0.7f else 1f)
        ) {
            Row(
                modifier = Modifier.padding(horizontal = 12.dp, vertical = 7.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(7.dp)
            ) {
                Box(
                    modifier = Modifier
                        .size(7.dp)
                        .clip(CircleShape)
                        .background(
                            if (isActive) BSyncColors.PrimaryText else BSyncColors.SecondaryText
                        )
                )
                Text(
                    text = badgeText,
                    color = if (isActive) BSyncColors.PrimaryText else BSyncColors.SecondaryText,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Medium
                )
            }
        }
    }
}

@Composable
private fun StopRingingCard(onStopRinging: () -> Unit) {
    Surface(
        color = BSyncColors.Surface,
        shape = RoundedCornerShape(16.dp),
        border = BorderStroke(1.dp, BSyncColors.PrimaryText),
        modifier = Modifier.fillMaxWidth()
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 14.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Row(
                modifier = Modifier
                    .weight(1f)
                    .padding(end = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                Box(
                    modifier = Modifier
                        .size(36.dp)
                        .clip(RoundedCornerShape(10.dp))
                        .background(BSyncColors.PrimaryText),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = Icons.Rounded.NotificationsActive,
                        contentDescription = null,
                        tint = BSyncColors.Background,
                        modifier = Modifier.size(18.dp)
                    )
                }

                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(
                        text = "Ringing Phone",
                        color = BSyncColors.PrimaryText,
                        fontSize = 15.sp,
                        fontWeight = FontWeight.SemiBold
                    )
                    Text(
                        text = "Triggered by your Mac",
                        color = BSyncColors.SecondaryText,
                        fontSize = 12.sp
                    )
                }
            }

            Button(
                onClick = onStopRinging,
                shape = RoundedCornerShape(10.dp),
                colors = ButtonDefaults.buttonColors(
                    containerColor = BSyncColors.PrimaryText,
                    contentColor = BSyncColors.Background
                )
            ) {
                Text(
                    text = "Stop Ringing",
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold
                )
            }
        }
    }
}

@Composable
private fun MasterToggleCard(
    enabled: Boolean,
    isBluetoothOff: Boolean,
    onToggle: (Boolean) -> Unit
) {
    Surface(
        color = BSyncColors.Surface,
        shape = RoundedCornerShape(16.dp),
        border = BorderStroke(1.dp, BSyncColors.CardBorder),
        modifier = Modifier.fillMaxWidth()
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clickable { onToggle(!enabled) }
                .padding(horizontal = 16.dp, vertical = 16.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Column(
                modifier = Modifier
                    .weight(1f)
                    .padding(end = 16.dp)
                    .alpha(if (isBluetoothOff) 0.65f else 1f),
                verticalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                Text(
                    text = "BLE Mirroring",
                    color = BSyncColors.PrimaryText,
                    fontSize = 16.sp,
                    fontWeight = FontWeight.SemiBold
                )
                Text(
                    text = when {
                        isBluetoothOff -> "Waiting for Bluetooth to turn back on..."
                        enabled -> "Broadcasting notifications and calls to your Mac"
                        else -> "Sync paused — no notifications or calls are sent"
                    },
                    color = BSyncColors.SecondaryText,
                    fontSize = 13.sp,
                    lineHeight = 18.sp
                )
            }

            Switch(
                checked = enabled,
                onCheckedChange = onToggle,
                modifier = Modifier.alpha(if (isBluetoothOff) 0.6f else 1f),
                colors = SwitchDefaults.colors(
                    checkedThumbColor = BSyncColors.Background,
                    checkedTrackColor = BSyncColors.PrimaryText,
                    checkedBorderColor = BSyncColors.PrimaryText,
                    uncheckedThumbColor = BSyncColors.SecondaryText,
                    uncheckedTrackColor = BSyncColors.TrackOff,
                    uncheckedBorderColor = BSyncColors.ElevatedBorder
                )
            )
        }
    }
}

@Composable
private fun ClipboardSyncCard(
    enabled: Boolean,
    canSend: Boolean,
    feedbackText: String?,
    onToggle: (Boolean) -> Unit,
    onSendClipboard: () -> Unit
) {
    Surface(
        color = BSyncColors.Surface,
        shape = RoundedCornerShape(16.dp),
        border = BorderStroke(1.dp, BSyncColors.CardBorder),
        modifier = Modifier.fillMaxWidth()
    ) {
        Column(modifier = Modifier.fillMaxWidth()) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clickable { onToggle(!enabled) }
                    .padding(horizontal = 16.dp, vertical = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Column(
                    modifier = Modifier
                        .weight(1f)
                        .padding(end = 16.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp)
                ) {
                    Text(
                        text = "Clipboard Sync",
                        color = BSyncColors.PrimaryText,
                        fontSize = 15.5.sp,
                        fontWeight = FontWeight.SemiBold
                    )
                    Text(
                        text = if (enabled) {
                            "Syncs plain text (up to 8 KB) with your Mac"
                        } else {
                            "Clipboard sync paused"
                        },
                        color = BSyncColors.SecondaryText,
                        fontSize = 12.5.sp,
                        lineHeight = 17.sp
                    )
                }

                Switch(
                    checked = enabled,
                    onCheckedChange = onToggle,
                    colors = SwitchDefaults.colors(
                        checkedThumbColor = BSyncColors.Background,
                        checkedTrackColor = BSyncColors.PrimaryText,
                        checkedBorderColor = BSyncColors.PrimaryText,
                        uncheckedThumbColor = BSyncColors.SecondaryText,
                        uncheckedTrackColor = BSyncColors.TrackOff,
                        uncheckedBorderColor = BSyncColors.ElevatedBorder
                    )
                )
            }

            HorizontalDivider(color = BSyncColors.CardBorder, thickness = 1.dp)

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Text(
                    text = feedbackText ?: "Sends on app focus or via Share → Send to Mac",
                    color = if (feedbackText != null) BSyncColors.PrimaryText else BSyncColors.SecondaryText,
                    fontSize = 12.sp,
                    modifier = Modifier
                        .weight(1f)
                        .padding(end = 12.dp)
                )

                Button(
                    onClick = onSendClipboard,
                    enabled = canSend,
                    shape = RoundedCornerShape(10.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = BSyncColors.PrimaryText,
                        contentColor = BSyncColors.Background,
                        disabledContainerColor = BSyncColors.CardBorder,
                        disabledContentColor = BSyncColors.SecondaryText
                    )
                ) {
                    Icon(
                        imageVector = Icons.Rounded.ContentCopy,
                        contentDescription = null,
                        modifier = Modifier.size(14.dp)
                    )
                    Spacer(modifier = Modifier.width(6.dp))
                    Text(
                        text = "Send Clipboard",
                        fontSize = 12.5.sp,
                        fontWeight = FontWeight.SemiBold
                    )
                }
            }
        }
    }
}

@Composable
private fun PermissionChecklistCard(
    icon: ImageVector,
    title: String,
    subtitle: String,
    granted: Boolean?,
    onClick: () -> Unit
) {
    Surface(
        color = BSyncColors.Surface,
        shape = RoundedCornerShape(14.dp),
        border = BorderStroke(1.dp, BSyncColors.CardBorder),
        modifier = Modifier.fillMaxWidth()
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clickable(onClick = onClick)
                .padding(horizontal = 16.dp, vertical = 14.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Box(
                modifier = Modifier
                    .size(36.dp)
                    .clip(RoundedCornerShape(10.dp))
                    .background(BSyncColors.CardBorder),
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    imageVector = icon,
                    contentDescription = null,
                    tint = BSyncColors.PrimaryText,
                    modifier = Modifier.size(18.dp)
                )
            }

            Spacer(modifier = Modifier.width(14.dp))

            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(2.dp)
            ) {
                Text(
                    text = title,
                    color = BSyncColors.PrimaryText,
                    fontSize = 14.5.sp,
                    fontWeight = FontWeight.Medium
                )
                Text(
                    text = subtitle,
                    color = BSyncColors.SecondaryText,
                    fontSize = 12.sp,
                    lineHeight = 16.sp
                )
            }

            Spacer(modifier = Modifier.width(12.dp))

            if (granted == true) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Check,
                        contentDescription = "Granted",
                        tint = BSyncColors.PrimaryText,
                        modifier = Modifier.size(16.dp)
                    )
                    Text(
                        text = "Granted",
                        color = BSyncColors.PrimaryText,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Medium
                    )
                }
            } else {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(2.dp)
                ) {
                    Text(
                        text = if (granted == null) "Open" else "Grant",
                        color = BSyncColors.SecondaryText,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Medium
                    )
                    Icon(
                        imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                        contentDescription = "Open permission settings",
                        tint = BSyncColors.SecondaryText,
                        modifier = Modifier.size(18.dp)
                    )
                }
            }
        }
    }
}
