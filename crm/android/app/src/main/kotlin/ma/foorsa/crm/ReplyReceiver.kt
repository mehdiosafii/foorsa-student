package ma.foorsa.crm

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.RemoteInput
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

/**
 * Replying from a chat notification, like WhatsApp. The CRM sends each chat
 * notification with category CHAT_MESSAGE and a reply key that lets this
 * person answer that one conversation (notificationReply.service.ts in
 * foorsa-reward); the typed text goes to /api/chat/notification-reply with it,
 * without opening the app. Sent, the notification goes; not sent, it says so.
 */
class ReplyReceiver : BroadcastReceiver() {
    companion object {
        private const val ENDPOINT = "https://home.foorsa.ma/api/chat/notification-reply"
        private const val KEY_TEXT = "foorsa_reply_text"
        private const val EXTRA_KEY = "foorsa_reply_key"
        private const val EXTRA_ID = "foorsa_notification_id"
        private const val EXTRA_TITLE = "foorsa_title"
        private const val EXTRA_ROUTE = "foorsa_route"

        fun action(context: Context, id: Int, key: String, title: String, route: String): NotificationCompat.Action {
            val input = RemoteInput.Builder(KEY_TEXT).setLabel("Message").build()
            val intent = Intent(context, ReplyReceiver::class.java).apply {
                putExtra(EXTRA_KEY, key)
                putExtra(EXTRA_ID, id)
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_ROUTE, route)
            }
            // The typed text is added to the intent by the system, so it must be mutable.
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0)
            val pending = PendingIntent.getBroadcast(context, id, intent, flags)
            return NotificationCompat.Action.Builder(R.mipmap.ic_launcher_foreground, "Reply", pending)
                .addRemoteInput(input)
                .setAllowGeneratedReplies(false)
                .setSemanticAction(NotificationCompat.Action.SEMANTIC_ACTION_REPLY)
                .build()
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        val text = RemoteInput.getResultsFromIntent(intent)?.getCharSequence(KEY_TEXT)?.toString()?.trim().orEmpty()
        val key = intent.getStringExtra(EXTRA_KEY).orEmpty()
        val id = intent.getIntExtra(EXTRA_ID, 0)
        val title = intent.getStringExtra(EXTRA_TITLE).orEmpty()
        val route = intent.getStringExtra(EXTRA_ROUTE) ?: "/"
        if (text.isEmpty() || key.isEmpty()) return
        val result = goAsync()
        val app = context.applicationContext
        Thread {
            val ok = try { post(key, text) } catch (_: Exception) { false }
            try {
                if (ok) NotificationManagerCompat.from(app).cancel(id)
                else notSent(app, id, title, text, route)
            } catch (_: SecurityException) {
                // Notifications turned off meanwhile: nothing to show.
            } finally {
                result.finish()
            }
        }.start()
    }

    private fun post(key: String, text: String): Boolean {
        val connection = URL(ENDPOINT).openConnection() as HttpURLConnection
        return try {
            connection.requestMethod = "POST"
            connection.connectTimeout = 15_000
            connection.readTimeout = 15_000
            connection.doOutput = true
            connection.setRequestProperty("Content-Type", "application/json")
            val body = JSONObject().put("key", key).put("text", text).toString()
            connection.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            connection.responseCode == 200
        } finally {
            connection.disconnect()
        }
    }

    private fun notSent(context: Context, id: Int, title: String, text: String, route: String) {
        val open = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra(CrmMessagingService.EXTRA_ROUTE, route)
        }
        val pending = PendingIntent.getActivity(context, id, open, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val notification = NotificationCompat.Builder(context, "crm_messages")
            .setSmallIcon(R.mipmap.ic_launcher_foreground)
            .setColor(0xFF041229.toInt())
            .setContentTitle(if (title.isBlank()) "Reply not sent" else "Reply to $title not sent")
            .setContentText("Open Foorsa to send it: $text")
            .setStyle(NotificationCompat.BigTextStyle().bigText("Open Foorsa to send it: $text"))
            .setAutoCancel(true)
            .setContentIntent(pending)
            .build()
        NotificationManagerCompat.from(context).notify(id, notification)
    }
}
