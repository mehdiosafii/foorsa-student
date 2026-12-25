package ma.foorsa.crm

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.net.Uri
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

/**
 * The CRM's notifications on Android. The CRM sends data-only messages
 * (fcmPush.service.ts: title, body, type, route), so the app draws them:
 * a call in its own high-priority channel, everything else as a message.
 * A tap opens the app on the message's route.
 */
class CrmMessagingService : FirebaseMessagingService() {
    companion object {
        const val EXTRA_ROUTE = "foorsa_crm_route"
        private const val CHANNEL_MESSAGES = "crm_messages"
        private const val CHANNEL_TEAM = "crm_team"
        private const val CHANNEL_CALLS = "crm_calls"
    }

    override fun onMessageReceived(message: RemoteMessage) {
        val data = message.data
        val title = data["title"]?.takeIf { it.isNotBlank() } ?: message.notification?.title ?: "Foorsa CRM"
        val body = data["body"] ?: message.notification?.body ?: ""
        val isCall = data["type"] == "call"
        val route = data["route"]?.takeIf { it.startsWith("/") } ?: "/"
        val replyKey = data["replyKey"]?.takeIf { !isCall && data["category"] == "CHAT_MESSAGE" && it.isNotBlank() }
        // Colleagues and clients are told apart: a line of their own, and a sound for the team.
        val team = data["audience"] == "team"
        show(this, title, body, isCall, route, data["tag"] ?: data["route"] ?: title, replyKey, team, data["subtitle"])
    }

    override fun onNewToken(token: String) {
        // The CRM registers the token again the next time the app is opened
        // and someone is signed in (registerNativePushDevice).
    }

    private fun show(
        context: Context,
        title: String,
        body: String,
        isCall: Boolean,
        route: String,
        tag: String,
        replyKey: String? = null,
        team: Boolean = false,
        subtitle: String? = null,
    ) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) return
        ensureChannels(context)
        val open = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra(EXTRA_ROUTE, route)
        }
        val pending = PendingIntent.getActivity(
            context,
            route.hashCode(),
            open,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = NotificationCompat.Builder(context, if (isCall) CHANNEL_CALLS else if (team) CHANNEL_TEAM else CHANNEL_MESSAGES)
            .setSmallIcon(R.mipmap.ic_launcher_foreground)
            .setColor(if (team) 0xFFF5B800.toInt() else 0xFF041229.toInt())
            .setSubText(subtitle?.takeIf { it.isNotBlank() })
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setAutoCancel(true)
            .setContentIntent(pending)
            .setCategory(if (isCall) NotificationCompat.CATEGORY_CALL else NotificationCompat.CATEGORY_MESSAGE)
            .setPriority(if (isCall) NotificationCompat.PRIORITY_MAX else NotificationCompat.PRIORITY_HIGH)
        val id = tag.hashCode()
        if (replyKey != null) builder.addAction(ReplyReceiver.action(context, id, replyKey, title, route))
        NotificationManagerCompat.from(context).notify(id, builder.build())
    }

    private fun ensureChannels(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_MESSAGES, "Clients and CRM", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "Clients' messages and CRM alerts"
            }
        )
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_TEAM, "Team chat", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "Messages from your colleagues"
                setSound(
                    Uri.parse("android.resource://${context.packageName}/${R.raw.team_message}"),
                    AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_NOTIFICATION).build(),
                )
            }
        )
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_CALLS, "Calls", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "Incoming team and office calls"
            }
        )
    }
}
