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

    @Test
    fun noTwoAppsShareAPackageOrARow() {
        val packages = ContactExtras.APPS.flatMap { it.builds + it.pkg }
        assertEquals(packages.distinct(), packages)
        val rows = ContactExtras.APPS.map { it.mime }
        assertEquals(rows.distinct(), rows)
    }

    @Test
    fun telegraphIsATelegramWithItsOwnRows() {
        val telegraph = app("ir.ilmili.telegraph")
        assertEquals("https://t.me/+923001234567", telegraph.linkFor("923001234567"))
        assertEquals("vnd.android.cursor.item/vnd.ir.ilmili.telegraph.android.profile", telegraph.mime)
        assertTrue(telegraph.isTelegram)
        assertFalse(app("com.viber.voip").isTelegram)
    }

    @Test
    fun viberMatchesItsMessageRow() {
        // Its others on a phone: viber_number_call, google_voice_message, viber_out_call_viber, viber_out_call_none_viber.
        assertEquals("vnd.android.cursor.item/vnd.com.viber.voip.viber_number_message", app("com.viber.voip").mime)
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
