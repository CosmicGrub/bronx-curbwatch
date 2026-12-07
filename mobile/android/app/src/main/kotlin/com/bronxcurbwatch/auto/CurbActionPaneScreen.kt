package com.bronxcurbwatch.auto

import android.content.Intent
import android.net.Uri
import androidx.car.app.CarContext
import androidx.car.app.CarToast
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.ActionStrip
import androidx.car.app.model.Pane
import androidx.car.app.model.PaneTemplate
import androidx.car.app.model.Row
import androidx.car.app.model.Template
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import java.text.DateFormat
import java.util.Date

/**
 * Per-curb action pane.
 *   Pane actions : "Park Here & Arm"  |  "Route to Curb"
 *   Action strip : curb-side Flip pill  "[West] East"  <->  "West [East]"
 * In session mode (`isSession = true`) the pane manages the car that is already parked.
 */
class CurbActionPaneScreen(
    carContext: CarContext,
    initialSegmentId: String,
    private val isSession: Boolean,
) : Screen(carContext) {

    /** Shown curb. Flipping sides swaps this and refreshes in place; pushing a new Screen per flip would exhaust the host's 5-template task limit. */
    private var segmentId: String = initialSegmentId

    private val onChanged: () -> Unit = { invalidate() }

    init {
        lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onStart(owner: LifecycleOwner) = AutomotiveState.addListener(onChanged)
            override fun onStop(owner: LifecycleOwner) = AutomotiveState.removeListener(onChanged)
        })
    }

    override fun onGetTemplate(): Template {
        val session = AutomotiveState.session?.takeIf { isSession }
        val curb = AutomotiveState.curbs.firstOrNull { it.segmentId == (session?.segmentId ?: segmentId) }

        val title = session?.title ?: curb?.title ?: "Curb unavailable"
        val sideName = session?.sideName ?: curb?.sideName ?: "Side A"
        val oppName = session?.oppositeSideName ?: curb?.oppositeSideName ?: "Side B"
        val lat = session?.lat ?: curb?.lat
        val lng = session?.lng ?: curb?.lng

        val pane = Pane.Builder()
        if (session == null && curb == null) {
            pane.addRow(Row.Builder().setTitle("This curb is no longer nearby").addText("Go back and pick another.").build())
        } else {
            val verdict = curb?.verdict
            val verdictTitle = when {
                session != null -> "Parked · ${session.statusLine.ifBlank { "monitoring" }}"
                verdict == "allowed" -> "OK to park here"
                verdict == "forbidden" -> "Do not park here"
                verdict == "unsure" -> "Not sure — read the signs"
                else -> "Restricted — read the rule"
            }
            val detailText = curb?.let { c -> c.detail.ifBlank { c.subtitle } }.orEmpty().ifBlank { "No extra detail" }
            pane.addRow(Row.Builder().setTitle(verdictTitle).addText(detailText).build())
            pane.addRow(
                Row.Builder().setTitle("Curb side")
                    .addText("$sideName curb  (other side: $oppName)").build()
            )
            session?.expiresAtMs?.let {
                pane.addRow(
                    Row.Builder().setTitle("Move or re-pay by")
                        .addText(DateFormat.getTimeInstance(DateFormat.SHORT).format(Date(it))).build()
                )
            }

            if (session == null) {
                pane.addAction(
                    Action.Builder().setTitle("Park Here & Arm").setOnClickListener {
                        AutomotiveState.dispatch(carContext, "onParkHere", mapOf("segmentId" to segmentId)) { handled ->
                            val msg = if (handled) "Armed: alerts set for $title" else "Saved. Open CurbWatch on your phone to arm alerts for $title"
                            CarToast.makeText(carContext, msg, CarToast.LENGTH_LONG).show()
                        }
                        screenManager.popToRoot()
                    }.build()
                )
            } else {
                pane.addAction(
                    Action.Builder().setTitle("I'm Leaving").setOnClickListener {
                        AutomotiveState.dispatch(carContext, "onDeparture", mapOf("segmentId" to session.segmentId)) { handled ->
                            val msg = if (handled) "Spot released" else "Saved. Open CurbWatch on your phone to release the spot"
                            CarToast.makeText(carContext, msg, CarToast.LENGTH_SHORT).show()
                        }
                        screenManager.popToRoot()
                    }.build()
                )
            }
            if (lat != null && lng != null) {
                pane.addAction(
                    Action.Builder().setTitle(if (session == null) "Route to Curb" else "Route to Car").setOnClickListener {
                        AutomotiveState.dispatch(carContext, "onRouteToCurb", mapOf("segmentId" to (session?.segmentId ?: segmentId)))
                        val label = Uri.encode(title)
                        // No navigation app installed on the phone/car makes startCarApp throw; do not crash the car app.
                        try {
                            carContext.startCarApp(
                                Intent(CarContext.ACTION_NAVIGATE, Uri.parse("geo:$lat,$lng?q=$lat,$lng($label)"))
                            )
                        } catch (e: RuntimeException) {
                            CarToast.makeText(carContext, "No navigation app available", CarToast.LENGTH_LONG).show()
                        }
                    }.build()
                )
            }
        }

        pane.addRow(
            Row.Builder().setTitle(CarFormat.DISCLAIMER_TITLE)
                .addText("${CarFormat.DISCLAIMER_TEXT} Phone data: ${CarFormat.ageLabel(System.currentTimeMillis(), AutomotiveState.curbsAtMs)}.").build()
        )

        val flipTitle = "[$sideName] $oppName  ⇄"
        val strip = ActionStrip.Builder().addAction(
            Action.Builder().setTitle(flipTitle).setOnClickListener {
                val target = session?.segmentId ?: segmentId
                val opposite = curb?.oppositeSegmentId
                val oppositeVisible = opposite != null && AutomotiveState.curbs.any { it.segmentId == opposite }
                AutomotiveState.dispatch(
                    carContext, "onFlipSide",
                    mapOf("segmentId" to target, "oppositeSegmentId" to opposite, "mode" to if (session != null) "session" else "preview")
                )
                if (session == null && oppositeVisible) {
                    segmentId = opposite!!
                    invalidate()
                } else {
                    CarToast.makeText(carContext, "Switched to $oppName curb", CarToast.LENGTH_SHORT).show()
                }
            }.build()
        ).build()

        return PaneTemplate.Builder(pane.build())
            .setTitle(title)
            .setHeaderAction(Action.BACK)
            .setActionStrip(strip)
            .build()
    }
}
