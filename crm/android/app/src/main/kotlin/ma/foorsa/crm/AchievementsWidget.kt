package ma.foorsa.crm

import android.appwidget.AppWidgetManager
import android.content.Context
import android.util.TypedValue
import android.view.View
import android.widget.RemoteViews
import ma.foorsa.crm.WidgetDay.objects
import ma.foorsa.crm.WidgetDay.words
import org.json.JSONObject

/** Somebody's own figures of the month on the home screen, as My achievements counts them; a tap opens that page. */
class AchievementsWidget : CrmWidget() {
    companion object {
        fun draw(context: Context, ids: IntArray) {
            if (ids.isEmpty()) return
            val card = WidgetDay.read(context)?.optJSONObject("achievements")
            val manager = AppWidgetManager.getInstance(context)
            for (id in ids) manager.updateAppWidget(id, face(context, card, WidgetDay.isWide(manager.getAppWidgetOptions(id))))
        }

        fun face(context: Context, card: JSONObject?, wide: Boolean): RemoteViews {
            val views = RemoteViews(context.packageName, if (wide) R.layout.achievements_widget_wide else R.layout.achievements_widget)
            views.setTextViewText(R.id.card_title, card?.words("title") ?: context.getString(R.string.achievements_widget_name))
            views.setTextViewText(R.id.card_value, card?.words("value").orEmpty())
            views.setViewVisibility(R.id.card_value, if (card == null) View.GONE else View.VISIBLE)
            views.setTextViewText(R.id.card_label, card?.words("label") ?: context.getString(R.string.achievements_widget_signed_out))
            views.removeAllViews(R.id.card_bars)
            val bars = card?.optJSONArray("bars").objects()
            val most = maxOf(bars.maxOfOrNull { it.optDouble("value", 0.0) } ?: 0.0, 1.0)
            bars.forEachIndexed { i, bar -> views.addView(R.id.card_bars, bar(context, bar, most, i == bars.size - 1, wide)) }
            if (wide) {
                val figures = card?.optJSONArray("figures").objects()
                views.setViewVisibility(R.id.card_line, if (figures.isEmpty()) View.GONE else View.VISIBLE)
                views.removeAllViews(R.id.card_figures)
                for (figure in figures) {
                    views.addView(R.id.card_figures, RemoteViews(context.packageName, R.layout.widget_figure).apply {
                        setTextViewText(R.id.figure_value, figure.optString("value"))
                        setTextViewText(R.id.figure_label, figure.optString("label"))
                    })
                }
            }
            views.setOnClickPendingIntent(R.id.widget_root, WidgetDay.open(context, card?.words("route") ?: "/", 1))
            return views
        }

        private fun bar(context: Context, bar: JSONObject, most: Double, now: Boolean, wide: Boolean): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.widget_bar)
            val value = bar.optDouble("value", 0.0)
            // A bar fills what the space above it leaves: a widget cannot set a height, only a padding.
            val above = ((1 - value / most) * (BAR_DP - 3)).toFloat()
            views.setViewPadding(R.id.bar, 0, TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, above, context.resources.displayMetrics).toInt(), 0, 0)
            views.setImageViewResource(R.id.bar, if (now) R.drawable.widget_bar_now else R.drawable.widget_bar)
            views.setTextViewText(R.id.bar_label, bar.optString("label"))
            views.setViewVisibility(R.id.bar_label, if (wide) View.VISIBLE else View.GONE)
            views.setContentDescription(R.id.bar, "${bar.optString("label")}, ${value.toInt()}")
            return views
        }

        /** The height of the bars in widget_bar.xml. */
        private const val BAR_DP = 38
    }

    override fun redraw(context: Context, ids: IntArray) = draw(context, ids)
}
