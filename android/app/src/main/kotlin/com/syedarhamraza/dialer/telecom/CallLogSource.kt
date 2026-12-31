package com.syedarhamraza.dialer.telecom

import android.content.ComponentName
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.CallLog.Calls
import android.telecom.TelecomManager
import kotlin.math.abs

/** Reads and edits the system call log (needs READ/WRITE_CALL_LOG, granted with the dialer role). */
object CallLogSource {
    private const val LIMIT = 500

    /** How many calls [newest] reads: more than anyone misses between two looks, and quick on any phone. */
    private const val NEWEST = 50

    private val PROJECTION = arrayOf(
        Calls._ID, Calls.NUMBER, Calls.CACHED_NAME, Calls.TYPE, Calls.DATE, Calls.DURATION,
        Calls.PHONE_ACCOUNT_COMPONENT_NAME, Calls.PHONE_ACCOUNT_ID, Calls.NUMBER_PRESENTATION, Calls.NEW, Calls.FEATURES,
        Calls.COUNTRY_ISO,
    )

    /**
     * The call log including calls that VoIP apps (WhatsApp...) share with the default dialer:
     * a constant on Android 17, a query parameter on 16.1, nothing before.
     */
    private val readUri: Uri
        get() = when {
            Build.VERSION.SDK_INT >= 37 -> Calls.CONTENT_URI_WITH_VOIP_CALLS
            Build.VERSION.SDK_INT >= 36 && Build.VERSION.SDK_INT_FULL >= Build.VERSION_CODES_FULL.BAKLAVA_1 ->
                Calls.CONTENT_URI.buildUpon().appendQueryParameter("include_voip_calls", "true").build()
            else -> Calls.CONTENT_URI
        }

    /**
     * Ids of the ordinary call log. Android hides apps' shared calls from it, so a row of
     * [readUri] missing here is an app's call; every other row is left as it always was.
     */
    private fun ordinaryIds(context: Context): Set<Long> = ids(context, Calls.CONTENT_URI).toSet()

    /** Every row's id in [uri], the last logged first. */
    private fun ids(context: Context, uri: Uri): List<Long> {
        val ids = mutableListOf<Long>()
        context.contentResolver.query(uri, arrayOf(Calls._ID), null, null, "${Calls._ID} DESC")
            ?.use { c -> while (c.moveToNext()) ids += c.getLong(0) }
        return ids
    }

    /**
     * Asks Telecom to call back a call-log row; for an app's row, that app places the call.
     * Telecom looks the row up by this URI, and plain `calls/<id>` hides apps' rows (Samsung
     * then dials it as an empty number), so it keeps [readUri]'s VoIP flag.
     */
    fun callBack(context: Context, id: Long) {
        context.getSystemService(TelecomManager::class.java)
            .placeCall(ContentUris.withAppendedId(readUri, id), Bundle())
    }

    private const val PENDING_FILE = "blocked_pending"

    /** Notes that we just blocked a call from [number] (blank for hidden callers). */
    fun rememberBlocked(context: Context, number: String) {
        context.getSharedPreferences(PENDING_FILE, Context.MODE_PRIVATE).edit()
            .putLong("${System.currentTimeMillis()}|$number", System.currentTimeMillis()).apply()
    }

    /**
     * Re-labels Telecom's "missed"/"rejected" entries for calls we blocked as blocked calls,
     * so they leave Recents and the missed-call count. Notes older than a day are dropped.
     */
    fun fixBlocked(context: Context) {
        val prefs = context.getSharedPreferences(PENDING_FILE, Context.MODE_PRIVATE)
        val pending = prefs.all.keys.toList()
        if (pending.isEmpty()) return
        val edit = prefs.edit()
        val now = System.currentTimeMillis()
        val values = ContentValues().apply {
            put(Calls.TYPE, Calls.BLOCKED_TYPE)
            put(Calls.BLOCK_REASON, Calls.BLOCK_REASON_CALL_SCREENING_SERVICE)
            put(Calls.NEW, 0)
            put(Calls.IS_READ, 1)
        }
        for (key in pending) {
            val at = key.substringBefore('|').toLongOrNull() ?: continue
            val number = key.substringAfter('|')
            val window = "${Calls.DATE} BETWEEN ? AND ? AND ${Calls.TYPE} IN (${Calls.MISSED_TYPE}, ${Calls.REJECTED_TYPE})"
            val (where, args) = if (number.isBlank()) {
                "$window AND ${Calls.NUMBER_PRESENTATION} != ${Calls.PRESENTATION_ALLOWED}" to arrayOf("${at - 10_000}", "${at + 60_000}")
            } else {
                "$window AND ${Calls.NUMBER} = ?" to arrayOf("${at - 10_000}", "${at + 60_000}", number)
            }
            val fixed = runCatching { context.contentResolver.update(Calls.CONTENT_URI, values, where, args) }.getOrDefault(0)
            if (fixed > 0 || now - at > 86_400_000) edit.remove(key)
        }
        edit.apply()
    }

    /**
     * Starts loading the files [rememberVonr] and [NetworkNames] write during a call, on
     * Android's own loader thread: their edit() on the main thread waited seconds on slow phones.
     */
    fun preload(context: Context) {
        context.getSharedPreferences(VONR_FILE, Context.MODE_PRIVATE)
        NetworkNames.preload(context)
    }

    private const val VONR_FILE = "vonr_calls"

    /**
     * Notes that the call created at [createdAt] went over VoNR: before Android 17 the call log
     * has no VoNR bit (and before it, OEMs don't set it), so [query] matches these by time.
     */
    fun rememberVonr(context: Context, createdAt: Long) {
        val prefs = context.getSharedPreferences(VONR_FILE, Context.MODE_PRIVATE)
        val edit = prefs.edit().putLong("$createdAt", createdAt)
        // shortcut: keeps the newest 500 (the log's LIMIT); older rows lose the mark, fine for a badge.
        prefs.all.keys.mapNotNull { it.toLongOrNull() }.sortedDescending().drop(LIMIT - 1).forEach { edit.remove("$it") }
        edit.apply()
    }

    /** When each call since [since] was and its number (blank when hidden), for [NetworkNames]' move from times to numbers. */
    internal fun numbersSince(context: Context, since: Long): List<Pair<Long, String>> {
        val out = mutableListOf<Pair<Long, String>>()
        context.contentResolver.query(
            readUri, arrayOf(Calls.DATE, Calls.NUMBER, Calls.NUMBER_PRESENTATION), "${Calls.DATE} >= ?", arrayOf("$since"), null,
        )?.use { c ->
            while (c.moveToNext()) {
                out += c.getLong(0) to if (c.getInt(2) == Calls.PRESENTATION_ALLOWED) c.getString(1).orEmpty() else ""
            }
        }
        return out
    }

    /** Newest first. `simId` matches the ids `CallBridge.getSims` returns. */
    fun query(context: Context): List<Map<String, Any?>> {
        fixBlocked(context)
        Vault.sweepCallLog(context)
        NumberDisplay.refresh(context)
        return rows(context, readUri)
    }

    /**
     * What a list that goes up to call [id], of [count] in all, is missing: the [NEWEST] calls, and every
     * call's id so it can drop the ones since deleted. Null when nothing was logged or deleted. Answers in
     * milliseconds where [query] takes seconds on some phones, since it reads few whole rows.
     */
    fun newest(context: Context, id: Long, count: Int): Map<String, Any?>? {
        fixBlocked(context)
        Vault.sweepCallLog(context)
        // The ids first: a call logged between the two reads is then extra in the rows, never lost.
        val ids = ids(context, readUri)
        if (ids.size == count && (ids.firstOrNull() ?: 0L) == id) return null
        NumberDisplay.refreshOnce(context)
        // The provider only takes a limit from the address: it ignores the one [rows] asks for.
        val uri = readUri.buildUpon().appendQueryParameter(Calls.LIMIT_PARAM_KEY, "$NEWEST").build()
        return mapOf("ids" to ids.toLongArray(), "rows" to rows(context, uri, NEWEST))
    }

    /** The first [max] calls of [uri], newest first. */
    private fun rows(context: Context, uri: Uri, max: Int = Int.MAX_VALUE): List<Map<String, Any?>> {
        val args = Bundle().apply {
            putStringArray(android.content.ContentResolver.QUERY_ARG_SORT_COLUMNS, arrayOf(Calls.DATE))
            putInt(
                android.content.ContentResolver.QUERY_ARG_SORT_DIRECTION,
                android.content.ContentResolver.QUERY_SORT_DIRECTION_DESCENDING,
            )
            putInt(android.content.ContentResolver.QUERY_ARG_LIMIT, LIMIT)
        }
        val rows = mutableListOf<Map<String, Any?>>()
        val ordinary = if (readUri == Calls.CONTENT_URI) null else ordinaryIds(context)
        val labels = mutableMapOf<String, String?>()
        val vonrTimes = context.getSharedPreferences(VONR_FILE, Context.MODE_PRIVATE).all.keys.mapNotNull { it.toLongOrNull() }
        val networkNames = NetworkNames.all(context)
        context.contentResolver.query(uri, PROJECTION, args, null)?.use { c ->
            while (rows.size < max && c.moveToNext()) {
                val component = c.getString(6)
                val accountId = c.getString(7)
                val pkg = component?.takeIf { ordinary != null && c.getLong(0) !in ordinary }
                    ?.let { ComponentName.unflattenFromString(it)?.packageName }
                val app = pkg?.let { p ->
                    labels.getOrPut(p) {
                        runCatching {
                            val pm = context.packageManager
                            pm.getApplicationLabel(pm.getApplicationInfo(p, 0)).toString()
                        }.getOrNull()
                    }
                }
                val number = c.getString(1).orEmpty()
                val simId = if (component != null && accountId != null) "$component|$accountId" else null
                rows += mapOf(
                    "id" to c.getLong(0),
                    "number" to number,
                    "formatted" to NumberDisplay.of(context, number, simId, c.getString(11).orEmpty())?.formatted,
                    // The contact's name when the call was logged; Android never updates it. For a contact
                    // without a name that's just the number, unspaced.
                    "name" to c.getString(2)?.takeIf { name ->
                        name.isNotBlank() && (name.any(Char::isLetter) || NumberKey.of(name) != NumberKey.of(number))
                    },
                    "networkName" to if (c.getInt(8) == Calls.PRESENTATION_ALLOWED) networkNames[NumberKey.of(number)] else null,
                    "type" to typeName(c.getInt(3)),
                    "date" to c.getLong(4),
                    "duration" to c.getLong(5),
                    "simId" to simId,
                    "presentation" to presentationName(c.getInt(8)),
                    "isNew" to (c.getInt(9) == 1),
                    "video" to (c.getInt(10) and Calls.FEATURES_VIDEO != 0),
                    // FEATURES_HD_CALL (API 30) and FEATURES_VOLTE (API 31) by value: minSdk is 29, and
                    // older phones just never set the bits.
                    "hd" to (c.getInt(10) and 0x4 != 0),
                    "wifi" to (c.getInt(10) and Calls.FEATURES_WIFI != 0),
                    "volte" to (c.getInt(10) and 0x40 != 0),
                    // FEATURES_VONR (API 37) by value, or seen live on 5G voice (Telecom logs the call's creation time).
                    "vonr" to (c.getInt(10) and 0x100 != 0 || vonrTimes.any { abs(it - c.getLong(4)) < 5_000 }),
                    // Uninstalled apps keep the package name as their label.
                    "appPackage" to pkg,
                    "app" to (app ?: pkg),
                )
            }
        }
        return rows
    }

    fun delete(context: Context, ids: List<Long>) {
        if (ids.isEmpty()) return
        val placeholders = ids.joinToString(",") { "?" }
        context.contentResolver.delete(
            Calls.CONTENT_URI, "${Calls._ID} IN ($placeholders)", ids.map(Long::toString).toTypedArray(),
        )
    }

    /** Marks missed calls as seen, like opening Recents does in Samsung's dialer, or only the one with [id]; how many it marked. */
    fun markMissedRead(context: Context, id: Long? = null): Int {
        val values = ContentValues().apply {
            put(Calls.NEW, 0)
            put(Calls.IS_READ, 1)
        }
        return context.contentResolver.update(
            Calls.CONTENT_URI, values, "${Calls.TYPE} = ? AND ${Calls.NEW} = 1" + (id?.let { " AND ${Calls._ID} = $it" } ?: ""),
            arrayOf(Calls.MISSED_TYPE.toString()),
        )
    }

    /** [caller]: who it was, as Recents shows them; blank when hidden. */
    data class Missed(val id: Long, val number: String, val caller: String, val date: Long)

    /** Unseen missed calls, newest first. */
    fun unseenMissed(context: Context): List<Missed> {
        fixBlocked(context)
        Vault.sweepCallLog(context)
        val out = mutableListOf<Missed>()
        val networkNames = NetworkNames.all(context)
        NumberDisplay.refresh(context)
        context.contentResolver.query(
            readUri,
            arrayOf(Calls.NUMBER, Calls.CACHED_NAME, Calls.DATE, Calls.PHONE_ACCOUNT_COMPONENT_NAME, Calls.PHONE_ACCOUNT_ID, Calls.NUMBER_PRESENTATION, Calls._ID),
            "${Calls.TYPE} = ? AND ${Calls.NEW} = 1",
            arrayOf(Calls.MISSED_TYPE.toString()),
            "${Calls.DATE} DESC",
        )?.use { c ->
            while (c.moveToNext()) {
                val number = c.getString(0).orEmpty()
                // Just logged, so the contact's name is still current.
                val caller = c.getString(1)?.takeIf { it.isNotBlank() }
                    ?: if (c.getInt(5) == Calls.PRESENTATION_ALLOWED) networkNames[NumberKey.of(number)] ?: number else ""
                out += Missed(c.getLong(6), number, NetworkNames.shown(context, caller, "${c.getString(3)}|${c.getString(4)}"), c.getLong(2))
            }
        }
        return out
    }

    private fun typeName(type: Int) = when (type) {
        Calls.INCOMING_TYPE -> "incoming"
        Calls.OUTGOING_TYPE -> "outgoing"
        Calls.MISSED_TYPE -> "missed"
        Calls.VOICEMAIL_TYPE -> "voicemail"
        Calls.REJECTED_TYPE -> "rejected"
        Calls.BLOCKED_TYPE -> "blocked"
        Calls.ANSWERED_EXTERNALLY_TYPE -> "answeredExternally"
        else -> "unknown"
    }

    private fun presentationName(p: Int) = when (p) {
        Calls.PRESENTATION_ALLOWED -> "allowed"
        Calls.PRESENTATION_RESTRICTED -> "private"
        Calls.PRESENTATION_PAYPHONE -> "payphone"
        else -> "unknown"
    }
}
