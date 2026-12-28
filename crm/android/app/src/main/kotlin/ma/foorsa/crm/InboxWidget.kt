package ma.foorsa.crm

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.text.format.DateFormat
import android.widget.RemoteViews
import org.json.JSONObject
import java.util.Date

/** No names or previews. A failed refresh must never look like an empty inbox. */
class InboxWidget : CrmWidget() {
    companion object {
        private const val EXPIRE = "ma.foorsa.crm.INBOX_EXPIRE"
        private const val ROUTE = "/api/conversation-os/open?next=/workspace/~/my-open"
        private const val HOUR = 3_600_000L

        fun current(day: JSONObject?, now: Long): JSONObject? {
            if (day?.optString("key").isNullOrBlank()) return null
            return day?.optJSONObject("inbox")?.takeIf {
                val time = it.optLong("asOf", 0)
                time > 0 && time <= now && now - time < HOUR && it.optInt("open", -1) >= 0
            }
        }

        fun face(context: Context, card: JSONObject?, signedIn: Boolean): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.inbox_widget)
            val asOf = card?.getLong("asOf")
            views.setTextViewText(R.id.inbox_count, card?.getInt("open")?.toString() ?: "—")
            val detail = when {
                !signedIn -> context.getString(R.string.attendance_widget_signed_out)
                asOf == null -> context.getString(R.string.inbox_unavailable)
                else -> context.getString(R.string.inbox_updated, DateFormat.getTimeFormat(context).format(Date(asOf)))
            }
            views.setTextViewText(R.id.inbox_detail, detail)
            views.setOnClickPendingIntent(R.id.widget_root, WidgetDay.open(context, ROUTE, 2))
            return views
        }

        @Synchronized
        fun draw(context: Context, ids: IntArray) {
            if (ids.isEmpty()) return
            val day = WidgetDay.read(context)
            val signedIn = !day?.optString("key").isNullOrBlank()
            val card = current(day, System.currentTimeMillis())
            val asOf = card?.getLong("asOf")
            val views = face(context, card, signedIn)
            AppWidgetManager.getInstance(context).updateAppWidget(ids, views)
            val expiry = PendingIntent.getBroadcast(context, 0, Intent(context, InboxWidget::class.java).setAction(EXPIRE), PendingIntent.FLAG_IMMUTABLE)
            val alarm = context.getSystemService(AlarmManager::class.java)
            if (asOf == null) alarm.cancel(expiry) else alarm.set(AlarmManager.RTC, asOf + HOUR, expiry)
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != EXPIRE) return super.onReceive(context, intent)
        val ids = WidgetDay.ids(context, InboxWidget::class.java)
        if (ids.isNotEmpty()) onUpdate(context, AppWidgetManager.getInstance(context), ids)
    }

    override fun redraw(context: Context, ids: IntArray) = draw(context, ids)
}
