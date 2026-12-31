package com.syedarhamraza.dialer.telecom

import android.telecom.Call
import android.telecom.DisconnectCause
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RangOutTest {
    /** Phones disagree on why a call nobody answered ended; each of these came in from one. */
    @Test
    fun aCallThatStoppedRingingRangOutWhateverTheReason() {
        for (cause in listOf(
            DisconnectCause.MISSED, DisconnectCause.UNKNOWN, DisconnectCause.OTHER, DisconnectCause.CANCELED,
            DisconnectCause.REMOTE, DisconnectCause.ANSWERED_ELSEWHERE, null,
        )) assertTrue("cause $cause", rangOut(Call.STATE_RINGING, cause))
        assertTrue(rangOut(Call.STATE_SIMULATED_RINGING, DisconnectCause.MISSED))
    }

    @Test
    fun aCallYouDeclinedOrThatFailedSaysSo() {
        for (cause in listOf(DisconnectCause.REJECTED, DisconnectCause.LOCAL, DisconnectCause.ERROR)) {
            assertFalse("cause $cause", rangOut(Call.STATE_RINGING, cause))
        }
    }

    /** Also the outgoing call a realme cancels and redials at once: its screen must not close in between. */
    @Test
    fun aCallThatWasNotRingingKeepsItsSummary() {
        for (state in listOf(Call.STATE_ACTIVE, Call.STATE_HOLDING, Call.STATE_DIALING, Call.STATE_CONNECTING, Call.STATE_DISCONNECTING, null)) {
            assertFalse("state $state", rangOut(state, DisconnectCause.MISSED))
            assertFalse("state $state", rangOut(state, DisconnectCause.CANCELED))
        }
    }
}
