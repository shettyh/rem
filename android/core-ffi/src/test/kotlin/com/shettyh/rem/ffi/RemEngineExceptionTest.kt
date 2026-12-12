package com.shettyh.rem.ffi

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.rem_ffi.RemFfiException

class RemEngineExceptionTest {

    @Test
    fun syncErrorParsesTerminalGooglePlayHttpStatuses() {
        val conflict = RemFfiException.Sync(
            "POST /v1/billing/google/verify failed with HTTP 409 [purchase_already_linked]: token owned by another account",
        ).toEngineException() as RemEngineException.Sync

        assertEquals(409, conflict.httpStatus)
        assertEquals("purchase_already_linked", conflict.errorCode)
        assertTrue(conflict.isTerminalBillingRejection)

        val badRequest = RemEngineException.Sync("HTTP 400 [invalid_purchase_token]")
        assertEquals(400, badRequest.httpStatus)
        assertTrue(badRequest.isTerminalBillingRejection)

        val forbidden = RemEngineException.Sync("HTTP 403 [purchase_revoked]")
        assertEquals(403, forbidden.httpStatus)
        assertTrue(forbidden.isTerminalBillingRejection)

        val serverError = RemEngineException.Sync("HTTP 503 [upstream_unavailable]")
        assertEquals(503, serverError.httpStatus)
        assertFalse(serverError.isTerminalBillingRejection)

        val plain = RemEngineException.Sync("connection reset")
        assertNull(plain.httpStatus)
        assertNull(plain.errorCode)
        assertFalse(plain.isTerminalBillingRejection)
    }
}
