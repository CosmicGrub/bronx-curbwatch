package com.bronxcurbwatch

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothClass
import android.bluetooth.BluetoothManager
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import androidx.car.app.connection.CarConnection
import androidx.core.content.ContextCompat
import com.bronxcurbwatch.auto.AutomotiveState
import com.bronxcurbwatch.auto.CurbItem
import com.bronxcurbwatch.auto.ParkedSession
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Hosts the Flutter UI and registers the three native channels:
 *   com.bronxcurbwatch/automotive  Dart <-> Android Auto car UI
 *   com.bronxcurbwatch/bluetooth   car-stereo auto-pin
 *   com.bronxcurbwatch/rtt         Wi-Fi scan + IEEE 802.11mc ranging
 */
class MainActivity : FlutterActivity() {

    private var automotive: MethodChannel? = null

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
                        AutomotiveState.wipe(this)
                        BluetoothAclReceiver.wipe(this)
                        ActivityTransitionReceiver.unregister(this) // also clears queued events (they carry locations)
                        result.success(null)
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

        MethodChannel(messenger, "com.bronxcurbwatch/rtt").setMethodCallHandler(WifiRttBridge(this))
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
