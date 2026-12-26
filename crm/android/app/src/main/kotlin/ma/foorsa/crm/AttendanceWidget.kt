package ma.foorsa.crm

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.util.TypedValue
import android.view.View
import android.widget.RemoteViews
import ma.foorsa.crm.WidgetDay.objects
import ma.foorsa.crm.WidgetDay.words
import org.json.JSONObject

/**
 * The attendance widget on the home screen: the day as the CRM's own
 * attendance card draws it, and a tap that opens the app on the check-in camera.
 */
class AttendanceWidget : CrmWidget() {
    companion object {
        private const val ACTION_TURN = "ma.foorsa.crm.ATTENDANCE_WIDGET_TURN"

        fun draw(context: Context, ids: IntArray) {
            if (ids.isEmpty()) return
            val now = System.currentTimeMillis()
            val moments = WidgetDay.read(context)?.optJSONArray("moments").objects()
            val current = moments.lastOrNull { it.optLong("from") <= now } ?: moments.firstOrNull()
            val manager = AppWidgetManager.getInstance(context)
            for (id in ids) manager.updateAppWidget(id, face(context, current, WidgetDay.isWide(manager.getAppWidgetOptions(id))))
            turnAt(context, moments.map { it.optLong("from") }.filter { it > now }.minOrNull())
        }

        fun face(context: Context, moment: JSONObject?, wide: Boolean): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.attendance_widget)
            val title = (if (wide) moment?.words("headline") else null) ?: moment?.words("title")
            val detail = (if (wide) moment?.words("note") else null) ?: moment?.words("detail")
            views.setTextViewText(R.id.widget_title, title ?: context.getString(R.string.attendance_widget_name))
            views.setTextViewText(R.id.widget_detail, detail ?: context.getString(R.string.attendance_widget_signed_out))
            views.setViewVisibility(R.id.widget_mark, if (wide) View.VISIBLE else View.GONE)
            views.setInt(R.id.widget_detail, "setMaxLines", if (moment == null) 2 else 1)
            views.setImageViewResource(R.id.widget_dot, when (moment?.optString("tone")) {
                "on" -> R.drawable.widget_dot_on
                "break" -> R.drawable.widget_dot_break
                "off" -> R.drawable.widget_dot_off
                else -> R.drawable.widget_dot_done
            })
            val steps = moment?.optJSONArray("steps").objects()
            val last = steps.indexOfLast { it.words("time") != null }
            views.removeAllViews(R.id.widget_steps)
            steps.forEachIndexed { i, step ->
                views.addView(R.id.widget_steps, step(context, step, wide,
                    before = if (i == 0) null else i <= last, after = if (i == steps.size - 1) null else i < last))
            }
            val button = moment?.words("button")
            views.setTextViewText(R.id.widget_button, button.orEmpty())
            views.setViewVisibility(R.id.widget_button, if (button == null) View.GONE else View.VISIBLE)
            views.setOnClickPendingIntent(R.id.widget_root, WidgetDay.open(context, moment?.words("route") ?: "/", 0))
            return views
        }

        /** One time of the day, and the way to it from its neighbours: null for none, true once walked. */
        private fun step(context: Context, step: JSONObject, wide: Boolean, before: Boolean?, after: Boolean?): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.widget_step)
            val time = step.words("time")
            val late = step.optBoolean("late")
            for ((id, walked) in listOf(R.id.step_before to before, R.id.step_after to after)) {
                views.setViewVisibility(id, if (walked == null) View.INVISIBLE else View.VISIBLE)
                views.setImageViewResource(id, if (walked == true) R.drawable.widget_way_done else R.drawable.widget_way)
            }
            views.setImageViewResource(R.id.step_circle, when {
                time == null -> R.drawable.widget_step_open
                late -> R.drawable.widget_step_late
                else -> R.drawable.widget_step_done
            })
            // Two views for each text rather than a colour set here, which would stay as it is when the phone's theme changes.
            views.setTextViewText(R.id.step_time, time.orEmpty())
            if (!wide) for (id in listOf(R.id.step_time, R.id.step_none)) views.setTextViewTextSize(id, TypedValue.COMPLEX_UNIT_SP, 10.5f)
            views.setViewVisibility(R.id.step_time, if (time == null) View.GONE else View.VISIBLE)
            views.setViewVisibility(R.id.step_none, if (time == null) View.VISIBLE else View.GONE)
            views.setTextViewText(R.id.step_label, step.optString("label"))
            views.setTextViewText(R.id.step_label_late, step.optString("label"))
            views.setViewVisibility(R.id.step_label, if (wide && !late) View.VISIBLE else View.GONE)
            views.setViewVisibility(R.id.step_label_late, if (wide && late) View.VISIBLE else View.GONE)
            return views
        }

        /** Draws again when the day moves on by itself: lunch is over, or a new day starts. */
        private fun turnAt(context: Context, at: Long?) {
            val alarms = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            val intent = Intent(context, AttendanceWidget::class.java).setAction(ACTION_TURN)
            val turn = PendingIntent.getBroadcast(context, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            if (at == null) alarms.cancel(turn) else alarms.set(AlarmManager.RTC, at, turn)
        }
    }

    override fun redraw(context: Context, ids: IntArray) = draw(context, ids)

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == ACTION_TURN) draw(context, WidgetDay.ids(context, AttendanceWidget::class.java)) else super.onReceive(context, intent)
    }
}
