package com.bronxcurbwatch.auto

import android.content.Intent
import android.content.pm.ApplicationInfo
import androidx.car.app.CarAppService
import androidx.car.app.Screen
import androidx.car.app.Session
import androidx.car.app.validation.HostValidator
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner

/**
 * Android Auto entry point. Declared in the manifest under the POI category (PARKING is deprecated since Car App Library 1.3), so the host shows
 * it in the launcher and allows [androidx.car.app.model.PlaceListMapTemplate].
 */
class CurbWatchCarAppService : CarAppService() {

    override fun createHostValidator(): HostValidator =
        if (applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0) {
            // Desktop Head Unit / sideloaded debug builds
            HostValidator.ALLOW_ALL_HOSTS_VALIDATOR
        } else {
            HostValidator.Builder(applicationContext)
                .addAllowedHosts(androidx.car.app.R.array.hosts_allowlist_sample)
                .build()
        }

    override fun onCreateSession(): Session = CurbWatchSession()
}

class CurbWatchSession : Session() {

    init {
        lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onCreate(owner: LifecycleOwner) {
                AutomotiveState.init(carContext)
                AutomotiveState.dispatch(carContext, "onCarConnected", mapOf("connected" to true, "surface" to "androidAuto"))
            }

            override fun onDestroy(owner: LifecycleOwner) {
                AutomotiveState.dispatch(carContext, "onCarConnected", mapOf("connected" to false, "surface" to "androidAuto"))
            }
        })
    }

    override fun onCreateScreen(intent: Intent): Screen = NearbyCurbsMapScreen(carContext)
}
