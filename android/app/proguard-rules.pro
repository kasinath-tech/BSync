# Keep BSync service and receiver entry points intact under R8
-keep class com.kasinath.bsync.service.BSyncForegroundService { *; }
-keep class com.kasinath.bsync.service.BSyncNotificationListener { *; }
-keep class com.kasinath.bsync.service.BootReceiver { *; }
-keep class com.kasinath.bsync.service.BluetoothStateReceiver { *; }
