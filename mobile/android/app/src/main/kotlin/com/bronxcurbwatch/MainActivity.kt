package com.bronxcurbwatch

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothClass
import android.bluetooth.BluetoothManager
import android.content.Context
import android.content.Intent
import android.os.PowerManager
import android.provider.Settings
import android.content.pm.PackageManager
import android.os.Build
import android.view.WindowManager
import androidx.car.app.connection.CarConnection
import androidx.core.content.ContextCompat
import com.bronxcurbwatch.auto.AutomotiveState
import com.bronxcurbwatch.auto.CurbItem
import com.bronxcurbwatch.auto.ParkedSession
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Hosts the Flutter UI and registers the native channels:
 *   com.bronxcurbwatch/automotive  Dart <-> Android Auto car UI
 *   com.bronxcurbwatch/bluetooth   car-stereo auto-pin
 *   com.bronxcurbwatch/rtt         Wi-Fi scan + IEEE 802.11mc ranging
 *   com.bronxcurbwatch/screen      FLAG_SECURE on screens that show plates, tickets, photos or saved places; setKeepOn keeps the screen awake during navigation; batteryUnrestricted / openBatterySettings for the 'keep guiding with the screen off' prompt
 */
class MainActivity : FlutterFragmentActivity() {

    companion object {
        /** Sent by the launcher shortcut and the Quick Settings tile. It only asks the app to show its confirmation. */
        const val ACTION_CONFIRM_PARK = "com.bronxcurbwatch.action.CONFIRM_PARK"
    }

    /** Set when a launch asked for the confirmation; read once by Dart through com.bronxcurbwatch/launch. */
    @Volatile private var pendingConfirmPark = false
    @Volatile private var pendingConfirmAt = 0L

    private fun noteLaunch(intent: Intent?) {
        if (intent?.action == ACTION_CONFIRM_PARK) {
            pendingConfirmPark = true
            pendingConfirmAt = android.os.SystemClock.elapsedRealtime()
            intent.action = Intent.ACTION_MAIN // a recreated activity must not replay it
        }
    }

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        noteLaunch(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        noteLaunch(intent)
    }

    private var automotive: MethodChannel? = null
    private var healthConnect: HealthConnectBridge? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        AutomotiveState.init(this)

        automotive = MethodChannel(messenger, "com.bronxcurbwatch/automotive").also { ch ->
            AutomotiveState.channel = ch
            ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    "ping" -> result.success("ok")
                    "updateNearbyCurbs" -> {
                        val raw = call.argument<List<Map<String, Any?>>>("curbs") ?: emptyList()
                        AutomotiveState.updateCurbs(
                            this, raw.mapNotNull { CurbItem.fromMap(it) },
                            call.argument<Number>("userLat")?.toDouble(), call.argument<Number>("userLng")?.toDouble(),
                        )
                        result.success(null)
                    }
                    "updateSession" -> {
                        @Suppress("UNCHECKED_CAST")
                        val m = (call.arguments as? Map<String, Any?>) ?: emptyMap()
                        AutomotiveState.updateSession(this, ParkedSession.fromMap(m))
                        result.success(null)
                    }
                    "drainPendingActions" -> result.success(AutomotiveState.drainPending(this))
                    "wipeLocalData" -> {
                        // Every store is wiped even if an earlier one fails; the answer is true only when ALL are verified empty,
                        // so Dart never reports "deleted" while queued locations remain.
                        val results = listOf(
                            runCatching { AutomotiveState.wipe(this) }.getOrDefault(false),
                            runCatching { BluetoothAclReceiver.wipe(this) }.getOrDefault(false),
                            runCatching { ActivityTransitionReceiver.wipe(this) }.getOrDefault(false), // also stops updates, clears queued events
                        )
                        runCatching { CarStopNotifier.cancel(this) }
                        result.success(results.all { it })
                    }
                    else -> result.notImplemented()
                }
            }
        }

        // Tell Dart when the phone is projecting to a car.
        CarConnection(applicationContext).type.observe(this) { type ->
            automotive?.invokeMethod(
                "onCarConnected",
                mapOf("connected" to (type != CarConnection.CONNECTION_TYPE_NOT_CONNECTED),
                    "surface" to if (type == CarConnection.CONNECTION_TYPE_PROJECTION) "androidAuto" else if (type == CarConnection.CONNECTION_TYPE_NATIVE) "automotiveOs" else "none"),
            )
        }

        val bt = MethodChannel(messenger, "com.bronxcurbwatch/bluetooth")
        BluetoothAclReceiver.bridge = bt
        bt.setMethodCallHandler { call, result ->
            when (call.method) {
                "listBondedDevices" -> result.success(bondedDevices())
                "setTargetDevice" -> { BluetoothAclReceiver.setTarget(this, call.argument<String>("address")); result.success(null) }
                "getTargetDevice" -> result.success(BluetoothAclReceiver.target(this))
                "drainEvents" -> result.success(BluetoothAclReceiver.drain(this))
                else -> result.notImplemented()
            }
        }

        MethodChannel(messenger, "com.bronxcurbwatch/launch").setMethodCallHandler { call, result ->
            when (call.method) {
                "takeConfirmPark" -> {
                    // A request older than 45 seconds is stale (the app was slow to start, or something else asked): drop it.
                    val v = pendingConfirmPark && android.os.SystemClock.elapsedRealtime() - pendingConfirmAt < 45_000L
                    pendingConfirmPark = false
                    result.success(v)
                }
                else -> result.notImplemented()
            }
        }

        val act = MethodChannel(messenger, "com.bronxcurbwatch/activity")
        ActivityTransitionReceiver.bridge = act
        act.setMethodCallHandler { call, result ->
            when (call.method) {
                "isSupported" -> result.success(ActivityTransitionReceiver.playServicesAvailable(this))
                "start" -> ActivityTransitionReceiver.register(this) { ok -> runOnUiThread { result.success(ok) } }
                "stop" -> { ActivityTransitionReceiver.unregister(this); result.success(null) }
                "drainEvents" -> result.success(ActivityTransitionReceiver.drain(this))
                else -> result.notImplemented()
            }
        }

        // FLAG_SECURE while a screen with plates, tickets, photos or saved places is shown (see ScreenSecurity in Dart).
        MethodChannel(messenger, "com.bronxcurbwatch/screen").setMethodCallHandler { call, result ->
            when (call.method) {
                "setSecure" -> {
                    val secure = call.argument<Boolean>("secure") == true
                    runOnUiThread {
                        if (secure) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        else window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        result.success(null)
                    }
                }
                "batteryUnrestricted" -> {
                    // True when Android will not put this app under battery optimization (the main cause of guidance stopping with the screen off).
                    val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                    result.success(pm.isIgnoringBatteryOptimizations(packageName))
                }
                "openBatterySettings" -> {
                    // Opens the system list of battery-optimization exemptions. No special permission: the person chooses.
                    try {
                        startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        result.success(true)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }
                "setKeepOn" -> {
                    val on = call.argument<Boolean>("on") == true
                    runOnUiThread {
                        if (on) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        result.success(null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(messenger, "com.bronxcurbwatch/rtt").setMethodCallHandler(WifiRttBridge(this))
        healthConnect = HealthConnectBridge(this)
        MethodChannel(messenger, "com.bronxcurbwatch/steps").setMethodCallHandler(StepCounterBridge(this, healthConnect))
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (healthConnect?.onActivityResult(requestCode, resultCode, data) == true) return
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        AutomotiveState.channel = null
        BluetoothAclReceiver.bridge = null
        ActivityTransitionReceiver.bridge = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    @SuppressLint("MissingPermission")
    private fun bondedDevices(): List<Map<String, Any?>> {
        if (Build.VERSION.SDK_INT >= 31 &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.BLUETOOTH_CONNECT) != PackageManager.PERMISSION_GRANTED
        ) return emptyList()
        val adapter: BluetoothAdapter = (getSystemService(Context.BLUETOOTH_SERVICE) as BluetoothManager).adapter ?: return emptyList()
        return adapter.bondedDevices.map { d ->
            val cls = d.bluetoothClass?.deviceClass
            mapOf(
                "name" to (d.name ?: d.address),
                "address" to d.address,
                "isCarAudio" to (cls == BluetoothClass.Device.AUDIO_VIDEO_CAR_AUDIO || cls == BluetoothClass.Device.AUDIO_VIDEO_HANDSFREE),
            )
        }.sortedByDescending { it["isCarAudio"] as Boolean }
    }
}
