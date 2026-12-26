package ma.foorsa.crm

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.view.View
import android.widget.RemoteViews
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

/**
 * The attendance widget on the home screen: whether today is checked in, as
 * the CRM has it, and a tap that opens the app on the check-in camera.
 *
 * The page hands over the day after each clock-in ("attendanceWidget" on the
 * push channel); every half hour the widget reads it again by itself with the
 * key in it, which reads one person's attendance and records nothing
 * (attendanceWidget.service.ts in foorsa-reward). What it says, now and later
 * in the day, is written by the CRM (shared/attendanceWidget.ts there).
 */
class AttendanceWidget : AppWidgetProvider() {
    companion object {
        private const val ENDPOINT = "https://home.foorsa.ma/api/attendance-widget"
        private const val DAY = "day"
        private const val ACTION_TURN = "ma.foorsa.crm.ATTENDANCE_WIDGET_TURN"

        private fun kept(context: Context) = context.getSharedPreferences("attendance_widget", Context.MODE_PRIVATE)

        private fun ids(context: Context): IntArray =
            AppWidgetManager.getInstance(context).getAppWidgetIds(ComponentName(context, AttendanceWidget::class.java))

        /** The day as JSON from the CRM; null forgets it (signed out). False when it is not a day. */
        fun store(context: Context, day: String?): Boolean {
            val ok = day == null || try { JSONObject(day).getJSONArray("moments").length() > 0 } catch (_: Exception) { false }
            kept(context).edit().putString(DAY, if (ok) day else null).commit()
            draw(context, ids(context))
            return ok
        }

        private fun day(context: Context): JSONObject? =
            kept(context).getString(DAY, null)?.let { try { JSONObject(it) } catch (_: Exception) { null } }

        fun draw(context: Context, ids: IntArray) {
            if (ids.isEmpty()) return
            val now = System.currentTimeMillis()
            val list = day(context)?.optJSONArray("moments")
            val moments = (0 until (list?.length() ?: 0)).mapNotNull { list?.optJSONObject(it) }
            val current = moments.lastOrNull { it.optLong("from") <= now } ?: moments.firstOrNull()
            val views = RemoteViews(context.packageName, R.layout.attendance_widget)
            if (current == null) {
                views.setTextViewText(R.id.widget_title, context.getString(R.string.attendance_widget_name))
                views.setTextViewText(R.id.widget_detail, context.getString(R.string.attendance_widget_signed_out))
            } else {
                views.setTextViewText(R.id.widget_title, current.optString("title"))
                views.setTextViewText(R.id.widget_detail, current.optString("detail"))
            }
            val button = if (current == null || current.isNull("button")) "" else current.optString("button")
            views.setTextViewText(R.id.widget_button, button)
            views.setViewVisibility(R.id.widget_button, if (button.isEmpty()) View.GONE else View.VISIBLE)
            views.setImageViewResource(R.id.widget_dot, when (current?.optString("tone")) {
                "on" -> R.drawable.widget_dot_on
                "break" -> R.drawable.widget_dot_break
                "off" -> R.drawable.widget_dot_off
                else -> R.drawable.widget_dot_done
            })
            views.setOnClickPendingIntent(R.id.widget_root, open(context, current?.optString("route") ?: "/"))
            AppWidgetManager.getInstance(context).updateAppWidget(ids, views)
            turnAt(context, moments.map { it.optLong("from") }.filter { it > now }.minOrNull())
        }

        private fun open(context: Context, route: String): PendingIntent {
            val intent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
                // An action of its own, so a notification's intent is never the same one.
                action = "ma.foorsa.crm.ATTENDANCE_WIDGET"
                putExtra(CrmMessagingService.EXTRA_ROUTE, route)
            }
            return PendingIntent.getActivity(context, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        }

        /** Draws again when the day moves on by itself: lunch is over, or a new day starts. */
        private fun turnAt(context: Context, at: Long?) {
            val alarms = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            val intent = Intent(context, AttendanceWidget::class.java).setAction(ACTION_TURN)
            val turn = PendingIntent.getBroadcast(context, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            if (at == null) alarms.cancel(turn) else alarms.set(AlarmManager.RTC, at, turn)
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == ACTION_TURN) draw(context, ids(context)) else super.onReceive(context, intent)
    }

    override fun onUpdate(context: Context, manager: AppWidgetManager, appWidgetIds: IntArray) {
        draw(context, appWidgetIds)
        val key = day(context)?.optString("key").orEmpty()
        if (key.isEmpty()) return
        val result = goAsync()
        val app = context.applicationContext
        Thread {
            try {
                read(app, key)
            } catch (_: Exception) {
                // No answer: the widget keeps what it has.
            } finally {
                result.finish()
            }
        }.start()
    }

    private fun read(context: Context, key: String) {
        val connection = URL(ENDPOINT).openConnection() as HttpURLConnection
        try {
            connection.connectTimeout = 4_000
            connection.readTimeout = 4_000
            connection.useCaches = false
            connection.setRequestProperty("X-Widget-Key", key)
            val status = connection.responseCode
            val body = if (status == 200) connection.inputStream.bufferedReader().use { it.readText() } else null
            // The app may have signed somebody else in while this was on its way.
            if (day(context)?.optString("key") != key) return
            if (status == 401) store(context, null)
            else if (body != null) store(context, JSONObject(body).put("key", key).toString())
        } finally {
            connection.disconnect()
        }
    }
}
