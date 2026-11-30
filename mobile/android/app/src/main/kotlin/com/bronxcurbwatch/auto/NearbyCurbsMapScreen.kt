package com.bronxcurbwatch.auto

import androidx.car.app.CarContext
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.ActionStrip
import androidx.car.app.model.CarColor
import androidx.car.app.model.CarLocation
import androidx.car.app.model.ItemList
import androidx.car.app.model.Metadata
import androidx.car.app.model.Place
import androidx.car.app.model.PlaceListMapTemplate
import androidx.car.app.model.PlaceMarker
import androidx.car.app.model.Row
import androidx.car.app.model.Template
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import kotlin.math.roundToInt

/** Map + list of the closest curbs, colour-coded by the Dart rule engine's verdict. */
class NearbyCurbsMapScreen(carContext: CarContext) : Screen(carContext) {

    private val onChanged: () -> Unit = { invalidate() }

    init {
        AutomotiveState.init(carContext)
        lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onStart(owner: LifecycleOwner) = AutomotiveState.addListener(onChanged)
            override fun onStop(owner: LifecycleOwner) = AutomotiveState.removeListener(onChanged)
        })
    }

    override fun onGetTemplate(): Template {
        val curbs = AutomotiveState.curbs.take(MAX_ITEMS)
        val list = ItemList.Builder()
        if (curbs.isEmpty()) {
            list.setNoItemsMessage("Open Bronx CurbWatch on your phone to load nearby curbs.")
        }
        curbs.forEachIndexed { i, c ->
            val place = Place.Builder(CarLocation.create(c.lat, c.lng))
                .setMarker(PlaceMarker.Builder().setLabel("${i + 1}").setColor(colorFor(c.verdict)).build())
                .build()
            list.addItem(
                Row.Builder()
                    .setTitle(c.title)
                    .addText("${c.sideName} curb · ${c.distanceM.roundToInt()} m · ${labelFor(c.verdict)}")
                    .addText(c.detail.ifBlank { c.subtitle })
                    .setMetadata(Metadata.Builder().setPlace(place).build())
                    .setOnClickListener { screenManager.push(CurbActionPaneScreen(carContext, c.segmentId, false)) }
                    .build()
            )
        }

        val builder = PlaceListMapTemplate.Builder()
            .setTitle("Bronx CurbWatch")
            .setHeaderAction(Action.APP_ICON)
            .setItemList(list.build())
            .setCurrentLocationEnabled(true)

        val lat = AutomotiveState.userLat
        val lng = AutomotiveState.userLng
        if (lat != null && lng != null) {
            builder.setAnchor(Place.Builder(CarLocation.create(lat, lng)).build())
        }

        AutomotiveState.session?.let { s ->
            builder.setActionStrip(
                ActionStrip.Builder()
                    .addAction(
                        Action.Builder()
                            .setTitle("My car · ${s.sideName}")
                            .setOnClickListener { screenManager.push(CurbActionPaneScreen(carContext, s.segmentId, true)) }
                            .build()
                    ).build()
            )
        }
        return builder.build()
    }

    private fun colorFor(verdict: String): CarColor = when (verdict) {
        "allowed" -> CarColor.GREEN
        "forbidden" -> CarColor.RED
        else -> CarColor.YELLOW
    }

    private fun labelFor(verdict: String): String = when (verdict) {
        "allowed" -> "OK to park"
        "forbidden" -> "Do not park"
        else -> "Restricted"
    }

    private companion object {
        const val MAX_ITEMS = 6   // PlaceListMapTemplate item cap
    }
}
