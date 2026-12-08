package com.bronxcurbwatch.auto

import androidx.car.app.CarContext
import androidx.car.app.Screen
import android.Manifest
import android.content.pm.PackageManager
import android.text.SpannableString
import android.text.Spanned
import androidx.car.app.constraints.ConstraintManager
import androidx.car.app.model.Action
import androidx.car.app.model.ActionStrip
import androidx.car.app.model.CarColor
import androidx.car.app.model.CarLocation
import androidx.car.app.model.Distance
import androidx.car.app.model.DistanceSpan
import androidx.car.app.model.ItemList
import androidx.car.app.model.Metadata
import androidx.car.app.model.Place
import androidx.car.app.model.PlaceListMapTemplate
import androidx.car.app.model.PlaceMarker
import androidx.car.app.model.Row
import androidx.car.app.model.Template
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner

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
        val curbs = AutomotiveState.curbs.take(minOf(placeListLimit(), MAX_ROWS))
        val list = ItemList.Builder()
        if (curbs.isEmpty()) {
            list.setNoItemsMessage("Open Bronx CurbWatch on your phone to load nearby curbs. Street signs always rule.")
        }
        curbs.forEachIndexed { i, c ->
            val place = Place.Builder(CarLocation.create(c.lat, c.lng))
                .setMarker(PlaceMarker.Builder().setLabel("${i + 1}").setColor(colorFor(c.verdict)).build())
                .build()
            list.addItem(
                Row.Builder()
                    .setTitle(c.title)
                    .addText(distanceLine(c))
                    .addText(c.detail.ifBlank { c.subtitle })
                    .setMetadata(Metadata.Builder().setPlace(place).build())
                    .setOnClickListener { screenManager.push(CurbActionPaneScreen(carContext, c.segmentId, false)) }
                    .build()
            )
        }

        val builder = PlaceListMapTemplate.Builder()
            .setTitle(CarFormat.listTitle(System.currentTimeMillis(), AutomotiveState.curbsAtMs))
            .setHeaderAction(Action.APP_ICON)
            .setItemList(list.build())
        if (hasLocationPermission()) builder.setCurrentLocationEnabled(true)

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
        "unsure" -> "Not sure"
        else -> "Restricted"
    }

    /**
     * PlaceListMapTemplate rows must be browsable or carry a [DistanceSpan] (the library throws
     * IllegalArgumentException from setItemList otherwise). The span is rendered by the host in the
     * car's own units, so the leading character is a placeholder.
     */
    private fun distanceLine(c: CurbItem): CharSequence {
        val text = SpannableString(" · ${c.sideName} curb · ${labelFor(c.verdict)}")
        text.setSpan(
            DistanceSpan.create(Distance.create(c.distanceM.coerceAtLeast(0.0), Distance.UNIT_METERS)),
            0, 1, Spanned.SPAN_INCLUSIVE_INCLUSIVE,
        )
        return text
    }

    /** Item cap comes from the host (varies by car); fall back to the documented default of 6. */
    private fun placeListLimit(): Int = runCatching {
        carContext.getCarService(ConstraintManager::class.java)
            .getContentLimit(ConstraintManager.CONTENT_LIMIT_TYPE_PLACE_LIST)
    }.getOrDefault(DEFAULT_MAX_ITEMS).coerceIn(1, 20)

    private fun hasLocationPermission(): Boolean =
        carContext.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED ||
            carContext.checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED

    private companion object {
        /** Glanceable list: at most three rows on the car screen (the host limit can be higher). */
        const val MAX_ROWS = 3
        const val DEFAULT_MAX_ITEMS = 6
    }
}
