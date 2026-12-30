package com.nuvio.app.features.trakt

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class TraktAuthRepositoryTest {

    @Test
    fun `HTTP 400 permanently invalidates a rejected refresh token`() {
        assertEquals(
            TraktTokenRefreshResponseAction.INVALIDATE,
            traktTokenRefreshResponseAction(400),
        )
    }

    @Test
    fun `successful token responses are accepted`() {
        assertEquals(
            TraktTokenRefreshResponseAction.ACCEPT,
            traktTokenRefreshResponseAction(200),
        )
        assertEquals(
            TraktTokenRefreshResponseAction.ACCEPT,
            traktTokenRefreshResponseAction(201),
        )
    }

    @Test
    fun `non-400 failures preserve credentials for a later attempt`() {
        listOf(401, 429, 500, 503).forEach { status ->
            assertEquals(
                TraktTokenRefreshResponseAction.TRANSIENT_FAILURE,
                traktTokenRefreshResponseAction(status),
            )
        }
    }

    @Test
    fun `authorization url uses auth host and appends PKCE S256 parameters`() {
        val url = buildTraktAuthorizationUrl(
            clientId = "client-123",
            redirectUri = "nuvio://auth/trakt",
            state = "state-xyz",
            codeChallenge = "challenge-abc",
        )
        assertTrue(url.startsWith("https://auth.trakt.tv/oauth/authorize?"))
        assertTrue("client_id=client-123" in url)
        assertTrue("state=state-xyz" in url)
        assertTrue("code_challenge=challenge-abc" in url)
        assertTrue("code_challenge_method=S256" in url)
    }

    @Test
    fun `auth code request omits client_secret and includes code_verifier for PKCE apps`() {
        val payload = Json.parseToJsonElement(
            buildTraktAuthCodeRequestJson(
                code = "auth-code",
                clientId = "client-123",
                clientSecret = "",
                redirectUri = "nuvio://auth/trakt",
                codeVerifier = "verifier-xyz",
            ),
        ).jsonObject
        assertFalse("client_secret" in payload)
        assertEquals("verifier-xyz", payload["code_verifier"]?.jsonPrimitive?.content)
        assertEquals("authorization_code", payload["grant_type"]?.jsonPrimitive?.content)
    }

    @Test
    fun `auth code, device token, refresh, and revoke omit blank client_secret and keep non-blank`() {
        val deviceNoSecret = Json.parseToJsonElement(
            buildTraktDeviceTokenRequestJson("dev-code", "cid", " "),
        ).jsonObject
        assertFalse("client_secret" in deviceNoSecret)
        val deviceWithSecret = Json.parseToJsonElement(
            buildTraktDeviceTokenRequestJson("dev-code", "cid", "sec"),
        ).jsonObject
        assertEquals("sec", deviceWithSecret["client_secret"]?.jsonPrimitive?.content)

        val refreshNoSecret = Json.parseToJsonElement(
            buildTraktRefreshTokenRequestJson("rt", "cid", "", "nuvio://auth/trakt"),
        ).jsonObject
        assertFalse("client_secret" in refreshNoSecret)
        assertEquals("refresh_token", refreshNoSecret["grant_type"]?.jsonPrimitive?.content)
        val refreshWithSecret = Json.parseToJsonElement(
            buildTraktRefreshTokenRequestJson("rt", "cid", "sec", "nuvio://auth/trakt"),
        ).jsonObject
        assertEquals("sec", refreshWithSecret["client_secret"]?.jsonPrimitive?.content)

        val revokeNoSecret = Json.parseToJsonElement(
            buildTraktRevokeRequestJson("tok", "cid", ""),
        ).jsonObject
        assertFalse("client_secret" in revokeNoSecret)
        val revokeWithSecret = Json.parseToJsonElement(
            buildTraktRevokeRequestJson("tok", "cid", "sec"),
        ).jsonObject
        assertEquals("sec", revokeWithSecret["client_secret"]?.jsonPrimitive?.content)
    }
}
