package com.syedarhamraza.dialer

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ChatAppLinksTest {
    private fun app(pkg: String) = ContactExtras.APPS.single { it.pkg == pkg }

    @Test
    fun eachAppOpensAChatByItsOwnLink() {
        assertEquals("https://wa.me/923001234567", app("com.whatsapp").linkFor("923001234567"))
        assertEquals("https://wa.me/923001234567", app("com.whatsapp.w4b").linkFor("923001234567"))
        assertEquals("https://t.me/+923001234567", app("org.telegram.messenger").linkFor("923001234567"))
        assertEquals("viber://chat?number=%2B923001234567", app("com.viber.voip").linkFor("923001234567"))
        assertEquals("https://signal.me/#p/+923001234567", app("org.thoughtcrime.securesms").linkFor("923001234567"))
    }

    @Test
    fun onlyWhatsAppRowsHoldTheNumber() {
        assertTrue(app("com.whatsapp").rowHasNumber)
        assertTrue(app("com.whatsapp.w4b").rowHasNumber)
        // Telegram's profile row holds its user id, never a phone number.
        assertFalse(app("org.telegram.messenger").rowHasNumber)
        assertFalse(app("com.viber.voip").rowHasNumber)
    }

    /** SQL's LIKE, as the contacts database matches [ContactExtras.ChatApp.rows]. */
    private fun like(pattern: String, value: String) =
        Regex(pattern.split("%").joinToString(".*") { part -> part.split("_").joinToString(".") { Regex.escape(it) } }, RegexOption.IGNORE_CASE)
            .matches(value)

    @Test
    fun eachAppFindsOnlyItsOwnMessageRow() {
        val rows = ContactExtras.APPS.map { it.mime } + listOf(
            "vnd.android.cursor.item/vnd.com.viber.voip.viber_number_call",
            "vnd.android.cursor.item/vnd.com.viber.voip.viber_out_call_viber",
            "vnd.android.cursor.item/vnd.com.whatsapp.voip.call",
            "vnd.android.cursor.item/vnd.com.whatsapp.video.call",
            "vnd.android.cursor.item/vnd.org.telegram.messenger.android.call",
            "vnd.android.cursor.item/vnd.org.thoughtcrime.securesms.call",
            "vnd.android.cursor.item/phone_v2",
        )
        for (app in ContactExtras.APPS) assertEquals(listOf(app.mime), rows.filter { like(app.rows, it) })
    }

    @Test
    fun anAppShowsOnlyWhereItCanOpenAChat() {
        // Their row, by the row or by the number.
        assertTrue(ContactExtras.offersChat(hasRow = true, rowOpens = true, rowsForOthers = true, numberOpens = false))
        assertTrue(ContactExtras.offersChat(hasRow = true, rowOpens = false, rowsForOthers = true, numberOpens = true))
        assertFalse(ContactExtras.offersChat(hasRow = true, rowOpens = false, rowsForOthers = true, numberOpens = false))
        // No row: by the number, unless the app has rows for others and so isn't theirs.
        assertTrue(ContactExtras.offersChat(hasRow = false, rowOpens = false, rowsForOthers = false, numberOpens = true))
        assertFalse(ContactExtras.offersChat(hasRow = false, rowOpens = false, rowsForOthers = true, numberOpens = true))
        assertFalse(ContactExtras.offersChat(hasRow = false, rowOpens = false, rowsForOthers = false, numberOpens = false))
    }

    @Test
    fun telegramMatchesItsContactSyncRows() {
        assertEquals("vnd.android.cursor.item/vnd.org.telegram.messenger.android.profile", app("org.telegram.messenger").mime)
    }
}
