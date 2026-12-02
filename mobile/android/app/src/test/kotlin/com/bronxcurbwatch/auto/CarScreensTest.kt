package com.bronxcurbwatch.auto

import androidx.car.app.model.ActionStrip
import androidx.car.app.OnDoneCallback
import androidx.car.app.model.PaneTemplate
import androidx.car.app.model.PlaceListMapTemplate
import androidx.car.app.model.Row
import androidx.car.app.testing.TestCarContext
import androidx.test.core.app.ApplicationProvider
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Template-level checks only: they prove the templates build under the library's own validation, not that a car host renders them. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class CarScreensTest {
    private lateinit var ctx: TestCarContext

    private fun curb(i: Int) = CurbItem(
        segmentId = "seg$i", oppositeSegmentId = "opp$i", title = "Curb $i on a very long Bronx street name Avenue",
        subtitle = "sub", detail = "No standing 8AM-6PM Mon-Fri", lat = 40.85 + i * 0.001, lng = -73.88,
        distanceM = 40.0 * i, verdict = listOf("allowed", "restricted", "forbidden")[i % 3],
        sideName = "West", oppositeSideName = "East",
    )

    @Before fun setUp() {
        ctx = TestCarContext.createCarContext(ApplicationProvider.getApplicationContext())
        AutomotiveState.wipe(ctx)
    }

    @Test fun emptyListBuildsWithNoItemsMessage() {
        val t = NearbyCurbsMapScreen(ctx).onGetTemplate()
        assertTrue(t is PlaceListMapTemplate)
        assertNotNull((t as PlaceListMapTemplate).itemList?.noItemsMessage)
    }

    @Test fun populatedListBuildsRespectsLimitAndCarriesDisclaimerAndAge() {
        AutomotiveState.updateCurbs(ctx, (1..9).map(::curb), 40.85, -73.88)
        val t = NearbyCurbsMapScreen(ctx).onGetTemplate() as PlaceListMapTemplate
        val rows = t.itemList!!.items
        assertTrue("rows=${rows.size}", rows.size in 1..6)
        rows.forEach { assertTrue((it as Row).texts.size <= 2) }
        assertTrue(t.title.toString().contains("Signs rule"))
        assertTrue(t.title.toString().contains("updated"))
    }

    @Test fun paneBuildsWithinRowAndActionLimitsAndShowsDisclaimer() {
        AutomotiveState.updateCurbs(ctx, listOf(curb(1)), 40.85, -73.88)
        val t = CurbActionPaneScreen(ctx, "seg1", false).onGetTemplate() as PaneTemplate
        val pane = t.pane!!
        assertTrue(pane.rows.size <= 4)
        assertTrue(pane.actions.size <= 2)
        assertTrue(pane.rows.any { it.title.toString() == CarFormat.DISCLAIMER_TITLE })
    }

    @Test fun missingCurbStillBuildsPane() {
        val t = CurbActionPaneScreen(ctx, "gone", false).onGetTemplate() as PaneTemplate
        assertTrue(t.pane!!.rows.any { it.title.toString() == CarFormat.DISCLAIMER_TITLE })
    }

    @Test fun flipDoesNotPushScreens() {
        AutomotiveState.updateCurbs(ctx, listOf(curb(1), curb(2).copy(segmentId = "opp1", oppositeSegmentId = "seg1")), 40.85, -73.88)
        val screen = CurbActionPaneScreen(ctx, "seg1", false)
        ctx.getCarService(androidx.car.app.ScreenManager::class.java).push(screen)
        val before = ctx.getCarService(androidx.car.app.ScreenManager::class.java).stackSize
        repeat(8) {
            val strip: ActionStrip = (screen.onGetTemplate() as PaneTemplate).actionStrip!!
            strip.actions[0].onClickDelegate!!.sendClick(object : OnDoneCallback {
                override fun onSuccess(response: androidx.car.app.serialization.Bundleable?) {}
                override fun onFailure(response: androidx.car.app.serialization.Bundleable) {}
            })
        }
        assertEquals(before, ctx.getCarService(androidx.car.app.ScreenManager::class.java).stackSize)
    }
}
