package com.bronxcurbwatch

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Channel `com.bronxcurbwatch/steps`
 *   isSupported() -> bool   the phone has a step-counter sensor
 *   readTotal()   -> int?   steps since the phone last restarted (null when the sensor gives no reading within 4 s)
 *
 * The step counter is a hardware sensor that keeps counting while the app is closed; the app only reads it when it is open.
 * Nothing is registered in the background and no location is involved. Reading needs the ACTIVITY_RECOGNITION permission
 * (Android 10+), which the Dart side requests only after the person turns step counting on.
 */
class StepCounterBridge(ctx: Context, private val watch: HealthConnectBridge? = null) : MethodChannel.MethodCallHandler {
    private val sm = ctx.applicationContext.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    private val sensor: Sensor? = sm.getDefaultSensor(Sensor.TYPE_STEP_COUNTER)
    private val main = Handler(Looper.getMainLooper())

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isSupported" -> result.success(sensor != null)
            "readTotal" -> readTotal(result)
            else -> if (watch?.handle(call.method, call.argument<Int>("days") ?: 3, result) != true) result.notImplemented()
        }
    }

    private fun readTotal(result: MethodChannel.Result) {
        val s = sensor
        if (s == null) {
            result.success(null)
            return
        }
        var done = false
        lateinit var listener: SensorEventListener
        val finish: (Long?) -> Unit = { v ->
            if (!done) {
                done = true
                sm.unregisterListener(listener)
                result.success(v)
            }
        }
        listener = object : SensorEventListener {
            override fun onSensorChanged(e: SensorEvent) {
                finish(e.values[0].toLong())
            }

            override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
        }
        val ok = try {
            sm.registerListener(listener, s, SensorManager.SENSOR_DELAY_NORMAL)
        } catch (e: SecurityException) {
            false
        }
        if (!ok) {
            finish(null)
            return
        }
        main.postDelayed({ finish(null) }, 4000)
    }
}
