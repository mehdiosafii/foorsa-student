package ma.foorsa.crm

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.Intent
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
        private const val ROLLOVER = "ma.foorsa.crm.ACHIEVEMENTS_ROLLOVER"

        fun draw(context: Context, ids: IntArray) {
            if (ids.isEmpty()) return
            val card = WidgetDay.currentAchievements(WidgetDay.read(context))
            // Request a redraw even offline. Periodic widget updates also check expiry if Android delays the alarm.
            if (card != null) {
                val intent = Intent(context, AchievementsWidget::class.java).setAction(ROLLOVER)
                val redraw = PendingIntent.getBroadcast(context, 0, intent, PendingIntent.FLAG_IMMUTABLE)
                context.getSystemService(AlarmManager::class.java)
                    .set(AlarmManager.RTC, card.getLong("validUntil"), redraw)
            }
            val manager = AppWidgetManager.getInstance(context)
            for (id in ids) {
                // Below this width the six labels fit better under the figures.
                val width = manager.getAppWidgetOptions(id).getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH)
                manager.updateAppWidget(id, face(context, card, width >= 292))
            }
        }

        fun face(context: Context, card: JSONObject?, wide: Boolean): RemoteViews {
            val views = RemoteViews(context.packageName, if (wide) R.layout.achievements_widget_wide else R.layout.achievements_widget)
            views.setTextViewText(R.id.card_title, card?.words("title") ?: context.getString(R.string.achievements_widget_name))
            views.setTextViewText(R.id.card_value, card?.words("value").orEmpty())
            // The month's two figures, recruited then succeeded; one alone from what the CRM sent before there were two.
            val pair = card?.optJSONArray("pair").objects()
            val label = if (pair.isEmpty()) card?.words("label") else card?.words("month")
            views.setTextViewText(R.id.card_label, if (card == null) context.getString(R.string.achievements_widget_signed_out) else label.orEmpty())
            views.setViewVisibility(R.id.card_label, if (card == null || label != null) View.VISIBLE else View.GONE)
            views.setViewVisibility(R.id.card_value, if (card == null || pair.isNotEmpty()) View.GONE else View.VISIBLE)
            views.removeAllViews(R.id.card_pair)
            pair.forEachIndexed { i, figure ->
                views.addView(R.id.card_pair, RemoteViews(context.packageName, R.layout.widget_pair).apply {
                    setTextViewText(R.id.pair_value, figure.optString("value"))
                    setTextViewText(R.id.pair_label, figure.optString("label"))
                    setImageViewResource(R.id.pair_dot, if (i == 0) R.drawable.widget_dot_recruited else R.drawable.widget_dot_succeeded)
                })
            }
            views.removeAllViews(R.id.card_bars)
            val bars = card?.optJSONArray("bars").objects()
            val most = maxOf(bars.maxOfOrNull { maxOf(it.optDouble("value", 0.0), it.optDouble("recruited", 0.0)) } ?: 0.0, 1.0)
            bars.forEachIndexed { i, bar -> views.addView(R.id.card_bars, bar(context, bar, most, i == bars.size - 1)) }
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
            views.setOnClickPendingIntent(R.id.widget_root, WidgetDay.open(context, "/achievements?widget=mine", 1))
            return views
        }

        private fun bar(context: Context, bar: JSONObject, most: Double, now: Boolean): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.widget_bar)
            val value = bar.optDouble("value", 0.0)
            val recruited = if (bar.has("recruited")) bar.optDouble("recruited", 0.0) else null
            rise(context, views, R.id.bar, value / most, if (now) R.drawable.widget_bar_succeeded else R.drawable.widget_bar_succeeded_past)
            rise(context, views, R.id.bar_recruited, (recruited ?: 0.0) / most, if (now) R.drawable.widget_bar_recruited else R.drawable.widget_bar_recruited_past)
            views.setTextViewText(R.id.bar_label, bar.optString("label"))
            views.setContentDescription(R.id.bar, "${bar.optString("label")}, ${recruited?.let { "${it.toInt()} recruited, " }.orEmpty()}${value.toInt()} succeeded")
            return views
        }

        /** A bar fills what the space above it leaves: a widget cannot set a height, only a padding. */
        private fun rise(context: Context, views: RemoteViews, id: Int, share: Double, fill: Int) {
            val above = ((1 - share) * (BAR_DP - 3)).toFloat()
            views.setViewPadding(id, 0, TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, above, context.resources.displayMetrics).toInt(), 0, 0)
            views.setViewVisibility(id, if (share == 0.0) View.INVISIBLE else View.VISIBLE)
            views.setImageViewResource(id, fill)
        }

        /** The height of the bars in widget_bar.xml. */
        private const val BAR_DP = 30
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ROLLOVER) return super.onReceive(context, intent)
        val ids = WidgetDay.ids(context, AchievementsWidget::class.java)
        if (ids.isNotEmpty()) onUpdate(context, AppWidgetManager.getInstance(context), ids)
    }

    override fun redraw(context: Context, ids: IntArray) = draw(context, ids)
}
