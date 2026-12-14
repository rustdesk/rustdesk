package com.carriez.flutter_hbb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class InputGrantTest {
    @Test fun queuedActionsCannotCrossRevocationOrReauthorization() {
        var allowed = 1L
        val grant = InputGrant { it == allowed }
        var gestures = 0
        assertTrue(grant.accept(1) { gestures++ })
        val queued = grant.current
        assertTrue(grant.valid(queued))
        allowed = 0L
        assertFalse(grant.valid(queued))
        assertFalse(grant.accept(0) { gestures++ })
        allowed = 2L
        assertTrue(grant.accept(2) { gestures++ })
        assertFalse(grant.valid(queued))
        assertTrue(grant.accept(2) { gestures++ })
        assertEquals(2, gestures)
    }

    @Test fun unavailableSystemCapabilityBlocksImmediateAndDelayedInput() {
        var ready = false
        val grant = InputGrant { ready }
        assertFalse(grant.accept(1) {})
        ready = true
        assertTrue(grant.accept(1) {})
        ready = false
        assertFalse(grant.valid(1))
        assertFalse(grant.accept(1) {})
    }
}
