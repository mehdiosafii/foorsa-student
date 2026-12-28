package ma.foorsa.crm

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Bundle
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

/**
 * Today's attendance, monthly achievements and the personal MFC open count.
 *
 * The page hands it over after each clock-in ("attendanceWidget" on the push
 * channel); every half hour a widget reads it again by itself with the key in
 * it, which reads one person's figures and records nothing
 * (attendanceWidget.service.ts in foorsa-reward).
 */
object WidgetDay {
    private const val ENDPOINT = "https://home.foorsa.ma/api/attendance-widget"
    private const val DAY = "day"

    private fun kept(context: Context) = context.getSharedPreferences("attendance_widget", Context.MODE_PRIVATE)

    fun ids(context: Context, widget: Class<*>): IntArray =
        AppWidgetManager.getInstance(context).getAppWidgetIds(ComponentName(context, widget))

    /** The day as JSON from the CRM; null forgets it (signed out). False when it is not a day. */
    @Synchronized
    fun store(context: Context, day: String?): Boolean {
        val ok = day == null || try { JSONObject(day).has("moments") } catch (_: Exception) { false }
        kept(context).edit().putString(DAY, if (ok) day else null).commit()
        AttendanceWidget.draw(context, ids(context, AttendanceWidget::class.java))
        AchievementsWidget.draw(context, ids(context, AchievementsWidget::class.java))
        InboxWidget.draw(context, ids(context, InboxWidget::class.java))
        return ok
    }

    fun read(context: Context): JSONObject? =
        kept(context).getString(DAY, null)?.let { try { JSONObject(it) } catch (_: Exception) { null } }

    // Legacy cards have no year or expiry. Keep the attendance data and widget key intact.
    fun currentAchievements(day: JSONObject?, now: Long = System.currentTimeMillis()): JSONObject? =
        day?.optJSONObject("achievements")?.takeIf {
            now >= it.optLong("validFrom", Long.MAX_VALUE) && now < it.optLong("validUntil", 0L)
        }

    /** Asks the CRM for the day again, past the end of the broadcast that wanted it. */
    fun refresh(context: Context, broadcast: BroadcastReceiver) {
        val key = read(context)?.optString("key").orEmpty()
        if (key.isEmpty()) return
        val result = broadcast.goAsync()
        val app = context.applicationContext
        Thread {
            try {
                ask(app, key)
            } catch (_: Exception) {
                // No answer: the widgets keep what they have.
            } finally {
                result.finish()
            }
        }.start()
    }

    private fun ask(context: Context, key: String) {
        val connection = URL(ENDPOINT).openConnection() as HttpURLConnection
        try {
            connection.connectTimeout = 4_000
            connection.readTimeout = 4_000
            connection.useCaches = false
            connection.setRequestProperty("X-Widget-Key", key)
            val status = connection.responseCode
            val body = if (status == 200) connection.inputStream.bufferedReader().use { it.readText() } else null
            // The app may have signed somebody else in while this was on its way.
            synchronized(this) {
                val before = read(context)
                if (before?.optString("key") != key) return
                if (status == 401) store(context, null)
                else if (body != null) {
                    val day = JSONObject(body).put("key", key)
                    // Not counted this time: the achievements already here stay.
                    if (!day.has("achievements")) currentAchievements(before)?.let { day.put("achievements", it) }
                    store(context, day.toString())
                }
            }
        } finally {
            connection.disconnect()
        }
    }

    /** The CRM page a tap opens. Each widget has a number of its own, or the second would open the first's page. */
    fun open(context: Context, route: String, number: Int): PendingIntent {
        val intent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            // An action of its own, so a notification's intent is never the same one.
            action = "ma.foorsa.crm.ATTENDANCE_WIDGET"
            putExtra(CrmMessagingService.EXTRA_ROUTE, route)
        }
        return PendingIntent.getActivity(context, number, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    /** Four cells across rather than two: room for the longer words. */
    fun isWide(options: Bundle?) = (options?.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH) ?: 0) >= 230

    fun JSONArray?.objects(): List<JSONObject> = (0 until (this?.length() ?: 0)).mapNotNull { this?.optJSONObject(it) }

    fun JSONObject.words(name: String): String? = if (isNull(name)) null else optString(name).ifEmpty { null }
}

/** A widget that is drawn again when it is put down, resized, or the half hour is over. */
abstract class CrmWidget : AppWidgetProvider() {
    abstract fun redraw(context: Context, ids: IntArray)

    override fun onUpdate(context: Context, manager: AppWidgetManager, appWidgetIds: IntArray) {
        redraw(context, appWidgetIds)
        WidgetDay.refresh(context, this)
    }

    override fun onAppWidgetOptionsChanged(context: Context, manager: AppWidgetManager, id: Int, options: Bundle?) =
        redraw(context, intArrayOf(id))
}
