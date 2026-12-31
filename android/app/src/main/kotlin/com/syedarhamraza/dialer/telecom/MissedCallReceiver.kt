package com.syedarhamraza.dialer.telecom

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.text.format.DateUtils
import com.syedarhamraza.dialer.MainActivity
import com.syedarhamraza.dialer.AppLanguage
import com.syedarhamraza.dialer.R

/**
 * Telecom asks the default dialer to show missed-call notifications (and to restore them
 * after a reboot) with [android.telecom.TelecomManager.ACTION_SHOW_MISSED_CALLS_NOTIFICATION].
 * The notification is built from the call log itself, never from the broadcast's extras,
 * because this receiver is exported and any app could send it.
 */
class MissedCallReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        val result = goAsync()
        Thread {
            try {
                MissedCallNotifier.update(context)
            } finally {
                result.finish()
            }
        }.start()
    }
}

/** Missed calls shown at once: Android refuses an app's 51st notification, and the next ringing call needs one. */
private const val MAX_CARDS = 20

/**
 * What to change so each of the [unseen] missed calls (call log ids, newest first) has its own card:
 * the calls to post, oldest first so the newest ends up on top, and the [shown] tags to take down.
 */
internal fun missedCards(unseen: List<Long>, shown: List<String?>): Pair<List<Long>, List<String?>> {
    val wanted = unseen.take(MAX_CARDS)
    val tags = wanted.map { it.toString() }
    return wanted.filter { it.toString() !in shown }.reversed() to shown.filter { it !in tags }
}

object MissedCallNotifier {
    private const val CHANNEL = "missed_calls"
    private const val ID = 2 // with the call's log id as the tag

    /** Matches the notifications, one per call, and the icon's badge to the unseen missed calls in the call log. */
    fun update(context: Context) {
        val manager = context.getSystemService(NotificationManager::class.java)
        val missed = runCatching { CallLogSource.unseenMissed(context) }.getOrDefault(emptyList())
        val (new, gone) = missedCards(missed.map { it.id }, shown(manager))
        gone.forEach { manager.cancel(it, ID) }
        badge(context, missed.size)
        if (new.isEmpty()) return
        manager.createNotificationChannel(
            NotificationChannel(
                CHANNEL, AppLanguage.localized(context).getString(R.string.channel_missed), NotificationManager.IMPORTANCE_DEFAULT,
            )
        )
        new.forEach { id -> post(context, manager, missed.first { it.id == id }) }
    }

    private fun post(context: Context, manager: NotificationManager, call: CallLogSource.Missed) {
        val res = AppLanguage.localized(context).resources
        val (id, number, shown, date) = call
        val tag = id.toString()
        val caller = shown.ifBlank { res.getString(R.string.unknown) }
        val open = PendingIntent.getActivity(
            context, 0, MainActivity.openRecentsIntent(context),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val builder = Notification.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_missed_call)
            .setColor(0xFFD2463A.toInt()) // endRed in lib/features/in_call/call_controls.dart
            .setCategory(Notification.CATEGORY_MISSED_CALL)
            .setContentIntent(open)
            .setDeleteIntent(
                PendingIntent.getBroadcast(
                    context, id.toInt(),
                    Intent(context, CallActionReceiver::class.java).setAction(CallActionReceiver.ACTION_MISSED_DISMISSED)
                        .putExtra(CallActionReceiver.EXTRA_LOG_ID, id),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                )
            )
            .setAutoCancel(true)
            // Its own group, or Android 15 and older stack them. Android 16 always does, one line per call.
            .setGroup(tag)
            .setOnlyAlertOnce(true) // Telecom can ask twice at once
            .setWhen(date)
            .setShowWhen(true)
            .setContentTitle(res.getString(R.string.missed_call))
            .setContentText("$caller · ${time(context, date)}")
        if (number.isNotBlank()) {
            builder.addAction(action(context, res.getString(R.string.call_back), Intent(Intent.ACTION_CALL, Uri.fromParts("tel", number, null)), 1))
            builder.addAction(action(context, res.getString(R.string.message), Intent(Intent.ACTION_SENDTO, Uri.fromParts("smsto", number, null)), 2))
        }
        manager.notify(tag, ID, builder.build())
    }

    /** One call's notification was swiped away: it's seen, the others aren't. */
    fun dismissed(context: Context, id: Long?) {
        CallLogSource.markMissedRead(context, id)
        badge(context, shown(context.getSystemService(NotificationManager::class.java)).size)
    }

    private fun shown(manager: NotificationManager): List<String?> = manager.activeNotifications.filter { it.id == ID }.map { it.tag }

    /** Other launchers count the notifications; vivo's shows the number it's told, once its icon badge is allowed in Settings. */
    private fun badge(context: Context, count: Int) {
        if (!Build.MANUFACTURER.equals("vivo", ignoreCase = true)) return
        context.sendBroadcast(
            Intent("launcher.action.CHANGE_APPLICATION_NOTIFICATION_NUM")
                .addFlags(0x01000000) // FLAG_RECEIVER_INCLUDE_BACKGROUND, which vivo asks for and Android hides
                .putExtra("packageName", context.packageName)
                .putExtra("className", context.packageManager.getLaunchIntentForPackage(context.packageName)?.component?.className)
                .putExtra("notificationNum", count),
        )
    }

    /** When the call came in, in the text too: vivo's shade hides the notification's own time. */
    private fun time(context: Context, date: Long): String = DateUtils.formatDateTime(
        context, date,
        if (DateUtils.isToday(date)) DateUtils.FORMAT_SHOW_TIME
        else DateUtils.FORMAT_SHOW_TIME or DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_ABBREV_MONTH,
    )

    fun cancel(context: Context) {
        val manager = context.getSystemService(NotificationManager::class.java)
        shown(manager).forEach { manager.cancel(it, ID) }
        badge(context, 0)
    }

    private fun action(context: Context, title: String, intent: Intent, requestCode: Int): Notification.Action {
        val pending = PendingIntent.getActivity(
            context, requestCode, intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return Notification.Action.Builder(null, title, pending).build()
    }
}
