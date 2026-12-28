package ma.foorsa.crm

import android.view.View
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [34], qualifiers = "mdpi")
class WidgetTest {
    @Test fun entireWidgetAlwaysOpensItsDestination() {
        val app = RuntimeEnvironment.getApplication()
        fun tap(views: android.widget.RemoteViews, route: String) {
            val root = views.apply(app, FrameLayout(app))
            assertEquals(R.id.widget_root, root.id)
            assertTrue(root.performClick())
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            val intent = org.robolectric.Shadows.shadowOf(app).nextStartedActivity
            assertEquals(route, intent.getStringExtra(CrmMessagingService.EXTRA_ROUTE))
        }
        for (wide in listOf(true, false)) {
            tap(AchievementsWidget.face(app, null, wide), "/achievements?widget=mine")
            tap(AchievementsWidget.face(app, JSONObject("""{"route":"/"}"""), wide), "/achievements?widget=mine")
            tap(InboxWidget.face(app, JSONObject("""{"open":3,"asOf":1000}"""), true), "/api/conversation-os/open?next=/workspace/~/my-open")
            tap(InboxWidget.face(app, null, wide), "/api/conversation-os/open?next=/workspace/~/my-open")
        }
    }

    @Test fun inboxRequiresFreshSignedInCount() {
        val day = JSONObject("""{"key":"staff","inbox":{"open":0,"asOf":1000}}""")
        assertEquals(0, InboxWidget.current(day, 1000)?.getInt("open"))
        assertNotNull(InboxWidget.current(day, 3600999))
        assertNull(InboxWidget.current(day, 3601000))
        assertNull(InboxWidget.current(day, 999))
        day.remove("key")
        assertNull(InboxWidget.current(day, 1000))
        assertNull(InboxWidget.current(null, 1000))
    }

    private fun layout(root: View, width: Int, height: Int) {
        root.measure(View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(height, View.MeasureSpec.EXACTLY))
        root.layout(0, 0, width, height)
    }

    @Test fun inboxShowsRealZeroAndClearsOnLogout() {
        val context = RuntimeEnvironment.getApplication()
        val card = JSONObject("""{"open":0,"asOf":1000}""")
        for (width in listOf(130, 300)) {
            val view = InboxWidget.face(context, card, true).apply(context, FrameLayout(context))
            layout(view, width, 125)
            val count = view.findViewById<TextView>(R.id.inbox_count)
            val detail = view.findViewById<TextView>(R.id.inbox_detail)
            assertEquals("0", count.text.toString())
            assertTrue(detail.height > 0 && detail.bottom <= 125)
            InboxWidget.face(context, null, false).reapply(context, view)
            assertEquals("—", count.text.toString())
            assertEquals(context.getString(R.string.attendance_widget_signed_out), detail.text.toString())
        }
    }

    @Test fun sixMonthsFitBothSizes() {
        val context = RuntimeEnvironment.getApplication()
        val labels = listOf("Aug", "Sep", "Oct", "Nov", "Dec", "Jan")
        val card = JSONObject("""{"title":"My achievements","month":"January","pair":[{"label":"Recruited","value":"14"},{"label":"Succeeded","value":"8"}]}""")
        card.put("bars", JSONArray(labels.map { JSONObject().put("label", it).put("value", 8).put("recruited", 14) }))
        for (wide in listOf(false, true)) {
            val root = AchievementsWidget.face(context, card, wide).apply(context, FrameLayout(context))
            layout(root, if (wide) 292 else 145, 145)
            val bars = root.findViewById<LinearLayout>(R.id.card_bars)
            val pair = root.findViewById<LinearLayout>(R.id.card_pair)
            assertEquals(2, pair.childCount)
            for (i in 0..1) {
                val name = pair.getChildAt(i).findViewById<TextView>(R.id.pair_label)
                assertEquals(0, name.layout.getEllipsisCount(0))
            }
            assertEquals(6, bars.childCount)
            labels.forEachIndexed { i, name ->
                val column = bars.getChildAt(i)
                val label = column.findViewById<TextView>(R.id.bar_label)
                assertEquals(name, label.text.toString())
                assertEquals(View.VISIBLE, label.visibility)
                assertTrue("Month clipped: ${column.height} > ${bars.height}", column.height <= bars.height && label.height >= label.layout.height)
                assertEquals(0, label.layout.getEllipsisCount(0))
            }
        }
    }
}
