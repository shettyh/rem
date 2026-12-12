import { getPriceDisplay, getTrialDays } from './entitlements'
import { applySecurityHeaders } from './http'
import type { Env } from './types'

const TEXT_ENCODER = new TextEncoder()
const scriptHashCache = new Map<string, string>()

function escapeHtml(raw: string): string {
  return raw
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;')
}

function serializeJsString(raw: string): string {
  return JSON.stringify(raw)
    .replace(/</g, '\\u003c')
    .replace(/>/g, '\\u003e')
    .replace(/\u2028/g, '\\u2028')
    .replace(/\u2029/g, '\\u2029')
}

async function sha256Base64(input: string): Promise<string> {
  const cached = scriptHashCache.get(input)
  if (cached) return cached
  const digest = await crypto.subtle.digest('SHA-256', TEXT_ENCODER.encode(input))
  const bytes = new Uint8Array(digest)
  let binary = ''
  for (let i = 0; i < bytes.length; i++) {
    binary += String.fromCharCode(bytes[i])
  }
  const hash = btoa(binary)
  if (scriptHashCache.size >= 64) {
    scriptHashCache.clear()
  }
  scriptHashCache.set(input, hash)
  return hash
}

function buildCloudPageScript(trialDays: number, priceDisplay: string): string {
  const safeTrialDays = Number.isFinite(trialDays) && trialDays > 0 ? Math.floor(trialDays) : 30
  const safePriceJs = serializeJsString(priceDisplay)
  return `
      ;(() => {
        const SESSION_KEY = 'rem_web_session_v1'
        const PKCE_KEY = 'rem_web_pkce_v1'
        const DEVICE_ID_KEY = 'rem_web_device_id_v1'
        const DEFAULT_PRICE_DISPLAY = ${safePriceJs}
        const DEFAULT_TRIAL_DAYS = ${safeTrialDays}
        const ALLOWED_OAUTH_ERRORS = {
          access_denied: 'Sign-in was canceled.',
          user_cancelled_authorize: 'Sign-in was canceled.',
          oauth_failed: 'Sign-in could not be completed. Please try again.',
          invalid_state: 'Sign-in session expired or mismatched. Please try again.',
          invalid_code: 'Sign-in code expired. Please try again.',
          missing_code: 'Sign-in code was missing. Please try again.',
          invalid_request: 'Sign-in request was invalid. Please try again.',
          unauthorized_client: 'Sign-in client is not authorized. Please try again.',
          unsupported_response_type: 'Sign-in configuration error. Please try again.',
          invalid_scope: 'Sign-in permissions were not granted. Please try again.',
          provider_error: 'The sign-in provider returned an error. Please try again.',
          server_error: 'Sign-in is temporarily unavailable. Please try again.',
          temporarily_unavailable: 'Sign-in is temporarily unavailable. Please try again.',
        }

        const signedOutPanel = document.getElementById('signed-out-panel')
        const signedInPanel = document.getElementById('signed-in-panel')
        const btnGoogle = document.getElementById('btn-google')
        const btnApple = document.getElementById('btn-apple')
        const noProvidersMsg = document.getElementById('no-providers-msg')
        const accountEmail = document.getElementById('account-email')
        const statusBadge = document.getElementById('status-badge')
        const statusDetail = document.getElementById('status-detail')
        const btnStartTrial = document.getElementById('btn-start-trial')
        const btnSubscribePolar = document.getElementById('btn-subscribe-polar')
        const btnManageBilling = document.getElementById('btn-manage-billing')
        const btnSignOut = document.getElementById('btn-sign-out')
        const btnDeleteAccount = document.getElementById('btn-delete-account')
        const deleteConfirmBox = document.getElementById('delete-confirm-box')
        const deleteConfirmInput = document.getElementById('delete-confirm-input')
        const btnConfirmDelete = document.getElementById('btn-confirm-delete')
        const btnCancelDelete = document.getElementById('btn-cancel-delete')
        const feedback = document.getElementById('account-feedback')

        function resetDeleteConfirm() {
          deleteConfirmBox.classList.add('hidden')
          deleteConfirmInput.value = ''
          btnConfirmDelete.disabled = true
        }

        function setFeedback(text, kind) {
          feedback.textContent = text || ''
          feedback.className = kind ? 'feedback is-' + kind : 'feedback'
        }

        function base64Url(bytes) {
          let bin = ''
          for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i])
          return btoa(bin).replace(/\\+/g, '-').replace(/\\//g, '_').replace(/=+$/, '')
        }

        function randomBase64Url(len) {
          const buf = new Uint8Array(len)
          crypto.getRandomValues(buf)
          return base64Url(buf)
        }

        let memoizedDeviceId = null

        function getOrCreateDeviceId() {
          try {
            const existing = sessionStorage.getItem(DEVICE_ID_KEY)
            if (existing && /^web-[0-9a-f]{16,32}$/.test(existing)) {
              memoizedDeviceId = existing
              return existing
            }
          } catch {
            // Fall through to in-memory device ID.
          }
          if (memoizedDeviceId) {
            return memoizedDeviceId
          }
          const buf = new Uint8Array(16)
          crypto.getRandomValues(buf)
          let hex = ''
          for (let i = 0; i < buf.length; i++) {
            hex += buf[i].toString(16).padStart(2, '0')
          }
          const id = 'web-' + hex
          memoizedDeviceId = id
          try {
            sessionStorage.setItem(DEVICE_ID_KEY, id)
          } catch {
            // Ignore storage write failure.
          }
          return id
        }

        function isSafeHttpsUrl(raw) {
          if (typeof raw !== 'string' || !raw) return false
          try {
            return new URL(raw).protocol === 'https:'
          } catch {
            return false
          }
        }

        async function pkceChallenge(verifier) {
          const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(verifier))
          return base64Url(new Uint8Array(digest))
        }

        function getCanonicalRedirectUri() {
          const path = location.pathname.replace(/\\/{2,}/g, '/').replace(/\\/+$/, '') || '/premium'
          return location.origin + (path === '/cloud' ? '/cloud' : '/premium')
        }

        function loadSession() {
          try {
            const raw = sessionStorage.getItem(SESSION_KEY)
            return raw ? JSON.parse(raw) : null
          } catch {
            return null
          }
        }

        function saveSession(session) {
          try {
            if (!session) {
              sessionStorage.removeItem(SESSION_KEY)
            } else {
              sessionStorage.setItem(SESSION_KEY, JSON.stringify(session))
            }
          } catch {
            // Ignore storage write failure.
          }
        }

        function daysLeft(expiresAt) {
          if (!expiresAt) return null
          return Math.max(1, Math.ceil((expiresAt - Date.now()) / 86400000))
        }

        let inFlightRefresh = null

        function refreshSession(failedAccessToken, fallbackRefreshToken) {
          if (inFlightRefresh) {
            return inFlightRefresh
          }
          const latest = loadSession()
          if (latest && latest.accessToken && latest.accessToken !== failedAccessToken) {
            return Promise.resolve(latest)
          }
          const refreshToken = (latest && latest.refreshToken) || fallbackRefreshToken
          inFlightRefresh = (async () => {
            const refreshResp = await fetch('/v1/auth/refresh', {
              method: 'POST',
              headers: { 'Content-Type': 'application/json' },
              body: JSON.stringify({
                refreshToken,
                deviceId: getOrCreateDeviceId(),
              }),
            })
            if (refreshResp.ok) {
              const nextSession = await refreshResp.json()
              saveSession(nextSession)
              return nextSession
            }
            if (refreshResp.status === 401) {
              saveSession(null)
              renderSignedOut()
              throw new Error('Your session expired. Please sign in again.')
            }
            throw new Error('Could not refresh your session right now. Please try again.')
          })().finally(() => {
            inFlightRefresh = null
          })
          return inFlightRefresh
        }

        async function authedFetch(path, init = {}) {
          let session = loadSession()
          if (!session || !session.accessToken) throw new Error('Please sign in first.')

          const doFetch = (token) =>
            fetch(path, {
              ...init,
              headers: {
                ...(init.headers || {}),
                Authorization: 'Bearer ' + token,
              },
            })

          const initialAccessToken = session.accessToken
          let resp = await doFetch(initialAccessToken)
          if (resp.status === 401 && session.refreshToken) {
            session = await refreshSession(initialAccessToken, session.refreshToken)
            resp = await doFetch(session.accessToken)
          }
          return resp
        }

        function renderSignedOut() {
          resetDeleteConfirm()
          signedInPanel.classList.add('hidden')
          signedOutPanel.classList.remove('hidden')
        }

        function renderAccount(account) {
          resetDeleteConfirm()
          signedOutPanel.classList.add('hidden')
          signedInPanel.classList.remove('hidden')
          accountEmail.textContent = account.email || account.id
          btnDeleteAccount.classList.toggle('hidden', account.authMethod === 'dev_token')

          const ent = account.entitlement || {}
          const state = ent.state || 'none'
          const dLeft = daysLeft(ent.expiresAt)

          btnStartTrial.classList.toggle('hidden', !ent.canStartTrial)
          btnSubscribePolar.classList.toggle('hidden', !ent.canSubscribePolar)
          btnSubscribePolar.textContent =
            'Upgrade to Premium — ' + (ent.priceDisplay || DEFAULT_PRICE_DISPLAY)
          btnSubscribePolar.className =
            'btn' +
            (ent.canStartTrial ? ' btn-secondary' : '') +
            (ent.canSubscribePolar ? '' : ' hidden')
          btnManageBilling.classList.toggle('hidden', !ent.canManageBilling)
          btnManageBilling.className =
            'btn' +
            (state === 'past_due' ? '' : ' btn-secondary') +
            (ent.canManageBilling ? '' : ' hidden')

          if (state === 'self_hosted') {
            statusBadge.textContent = 'Self-hosted'
            statusBadge.className = 'badge is-ok'
            statusDetail.textContent = 'Sync is enabled on this self-hosted server.'
          } else if (state === 'trialing') {
            statusBadge.textContent = 'Trial · ' + (dLeft || 1) + 'd left'
            statusBadge.className = 'badge is-ok'
            statusDetail.textContent =
              'Your free trial is active across all your devices.'
          } else if (state === 'active') {
            statusBadge.textContent = ent.provider === 'allowlist' ? 'Active' : 'Premium active'
            statusBadge.className = 'badge is-ok'
            if (ent.provider === 'apple') {
              statusDetail.textContent =
                'Active via Apple App Store. Manage renewal in iOS Subscriptions.'
            } else if (ent.provider === 'google_play') {
              const dateLabel = ent.expiresAt
                ? new Date(ent.expiresAt).toLocaleDateString(undefined, {
                    month: 'short',
                    day: 'numeric',
                    year: 'numeric',
                  })
                : null
              const renewalNote = dateLabel
                ? (ent.cancelAtPeriodEnd ? ' Ends ' : ' Renews ') + dateLabel + '.'
                : ''
              statusDetail.textContent =
                'Active via Google Play. Manage renewal in Google Play Subscriptions.' +
                renewalNote
            } else if (ent.provider === 'allowlist') {
              statusDetail.textContent =
                'Cloud Sync is active for your account across all your devices.'
            } else {
              const dateLabel = ent.expiresAt
                ? new Date(ent.expiresAt).toLocaleDateString(undefined, {
                    month: 'short',
                    day: 'numeric',
                    year: 'numeric',
                  })
                : null
              const renewalNote = dateLabel
                ? (ent.cancelAtPeriodEnd ? ' Ends ' : ' Renews ') + dateLabel + '.'
                : ''
              statusDetail.textContent =
                'Your rem Premium subscription is active across all devices.' + renewalNote
            }
          } else if (state === 'past_due') {
            statusBadge.textContent = 'Payment issue'
            statusBadge.className = 'badge is-warn'
            if (ent.provider === 'google_play') {
              statusDetail.textContent =
                'There was a Google Play renewal issue. Please update your payment method in Google Play Subscriptions to keep syncing.'
            } else if (ent.provider === 'apple') {
              statusDetail.textContent =
                'There was an App Store renewal issue. Please update your payment method in iOS Subscriptions to keep syncing.'
            } else {
              statusDetail.textContent =
                'There was a renewal issue. Please update your payment method to keep syncing.'
            }
          } else if (state === 'expired') {
            statusBadge.textContent = 'Sync paused'
            statusBadge.className = 'badge is-warn'
            statusDetail.textContent =
              'Your trial or plan ended. Your local cards remain safe on your devices.'
          } else {
            statusBadge.textContent = 'Not active yet'
            statusBadge.className = 'badge is-neutral'
            statusDetail.textContent =
              'Start your ' +
              (ent.trialDays || DEFAULT_TRIAL_DAYS) +
              '-day free trial (no card required) or upgrade to Premium below.'
          }
        }

        async function startOAuth(provider) {
          setFeedback('', '')
          const verifier = randomBase64Url(48)
          const challenge = await pkceChallenge(verifier)
          const state = randomBase64Url(16)
          const redirectUri = getCanonicalRedirectUri()
          sessionStorage.setItem(PKCE_KEY, JSON.stringify({ verifier, state, redirectUri }))

          const url = new URL('/v1/auth/' + provider + '/start', location.origin)
          url.searchParams.set('redirect_uri', redirectUri)
          url.searchParams.set('code_challenge', challenge)
          url.searchParams.set('code_challenge_method', 'S256')
          url.searchParams.set('state', state)
          location.assign(url.toString())
        }

        async function handleOAuthCallbackIfPresent(callbackParams) {
          const code = callbackParams.code
          const state = callbackParams.state
          const err = callbackParams.err
          if (!code && !err) return false

          let pkce = null
          try {
            pkce = JSON.parse(sessionStorage.getItem(PKCE_KEY) || 'null')
          } catch {
            pkce = null
            sessionStorage.removeItem(PKCE_KEY)
          }

          if (err) {
            if (!pkce || typeof pkce.state !== 'string' || pkce.state !== state) {
              return false
            }
            sessionStorage.removeItem(PKCE_KEY)
            const message = Object.prototype.hasOwnProperty.call(ALLOWED_OAUTH_ERRORS, err)
              ? ALLOWED_OAUTH_ERRORS[err]
              : 'Sign-in could not be completed. Please try again.'
            setFeedback(message, 'error')
            return false
          }

          if (!pkce || !pkce.verifier || typeof pkce.state !== 'string' || pkce.state !== state) {
            setFeedback('Sign-in session mismatch. Please try signing in again.', 'error')
            return false
          }
          sessionStorage.removeItem(PKCE_KEY)

          const resp = await fetch('/v1/auth/exchange', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({
              code,
              codeVerifier: pkce.verifier,
              redirectUri: pkce.redirectUri,
              deviceId: getOrCreateDeviceId(),
            }),
          })
          const data = await resp.json().catch(() => ({}))
          if (!resp.ok) {
            setFeedback(data.error || 'Could not complete sign-in.', 'error')
            return false
          }
          saveSession(data)
          return true
        }

        async function refreshAccount() {
          const resp = await authedFetch('/v1/account')
          if (!resp.ok) throw new Error('Could not load account status.')
          const account = await resp.json()
          renderAccount(account)
          return account
        }

        btnGoogle.addEventListener('click', () => startOAuth('google'))
        btnApple.addEventListener('click', () => startOAuth('apple'))

        btnSubscribePolar.addEventListener('click', async () => {
          btnSubscribePolar.disabled = true
          setFeedback('', '')
          try {
            const resp = await authedFetch('/v1/billing/polar/checkout', { method: 'POST' })
            const data = await resp.json().catch(() => ({}))
            if (!resp.ok || !data.checkoutUrl) {
              throw new Error(data.message || data.error || 'Could not start Polar checkout.')
            }
            if (!isSafeHttpsUrl(data.checkoutUrl)) {
              throw new Error('Invalid checkout URL returned by server.')
            }
            location.assign(data.checkoutUrl)
          } catch (err) {
            setFeedback(err instanceof Error ? err.message : 'Failed to start checkout.', 'error')
            btnSubscribePolar.disabled = false
          }
        })

        btnManageBilling.addEventListener('click', async () => {
          btnManageBilling.disabled = true
          setFeedback('', '')
          try {
            const resp = await authedFetch('/v1/billing/polar/portal', { method: 'POST' })
            const data = await resp.json().catch(() => ({}))
            if (!resp.ok || !data.portalUrl) {
              throw new Error(data.message || data.error || 'Could not open billing portal.')
            }
            if (!isSafeHttpsUrl(data.portalUrl)) {
              throw new Error('Invalid billing portal URL returned by server.')
            }
            location.assign(data.portalUrl)
          } catch (err) {
            setFeedback(
              err instanceof Error ? err.message : 'Failed to open billing portal.',
              'error',
            )
            btnManageBilling.disabled = false
          }
        })

        btnStartTrial.addEventListener('click', async () => {
          btnStartTrial.disabled = true
          setFeedback('', '')
          try {
            const resp = await authedFetch('/v1/trial/start', { method: 'POST' })
            const data = await resp.json().catch(() => ({}))
            if (!resp.ok) {
              throw new Error(data.message || data.error || 'Could not start free trial.')
            }
            renderAccount(data)
            setFeedback(
              'Your free trial is now active. Return to rem on Desktop or iPhone to sync.',
              'success',
            )
          } catch (err) {
            setFeedback(err instanceof Error ? err.message : 'Failed to start trial.', 'error')
          } finally {
            btnStartTrial.disabled = false
          }
        })

        btnSignOut.addEventListener('click', async () => {
          const session = loadSession()
          saveSession(null)
          renderSignedOut()
          setFeedback('Signed out.', '')
          if (session && session.refreshToken) {
            fetch('/v1/auth/logout', {
              method: 'POST',
              headers: { 'Content-Type': 'application/json' },
              body: JSON.stringify({ refreshToken: session.refreshToken }),
            }).catch(() => {})
          }
        })

        btnDeleteAccount.addEventListener('click', () => {
          setFeedback('', '')
          deleteConfirmBox.classList.remove('hidden')
          deleteConfirmInput.value = ''
          btnConfirmDelete.disabled = true
          deleteConfirmInput.focus()
        })

        deleteConfirmInput.addEventListener('input', () => {
          btnConfirmDelete.disabled = deleteConfirmInput.value.trim() !== 'DELETE'
        })

        btnCancelDelete.addEventListener('click', () => {
          resetDeleteConfirm()
          setFeedback('', '')
        })

        btnConfirmDelete.addEventListener('click', async () => {
          if (deleteConfirmInput.value.trim() !== 'DELETE') return
          btnConfirmDelete.disabled = true
          btnCancelDelete.disabled = true
          btnDeleteAccount.disabled = true
          setFeedback('', '')
          try {
            const resp = await authedFetch('/v1/account', { method: 'DELETE' })
            const data = await resp.json().catch(() => ({}))
            if (!resp.ok) {
              throw new Error(data.message || data.error || 'Could not delete cloud account.')
            }
            saveSession(null)
            renderSignedOut()
            setFeedback(
              'Your cloud account and synced data have been permanently deleted. Your local cards remain untouched.',
              'success',
            )
          } catch (err) {
            setFeedback(
              err instanceof Error ? err.message : 'Could not delete cloud account.',
              'error',
            )
            btnConfirmDelete.disabled = deleteConfirmInput.value.trim() !== 'DELETE'
          } finally {
            btnCancelDelete.disabled = false
            btnDeleteAccount.disabled = false
          }
        })

        ;(async () => {
          const initialParams = new URLSearchParams(location.search)
          const oauthCode = initialParams.get('code')
          const oauthState = initialParams.get('state')
          const oauthError = initialParams.get('error')
          const billingSuccess = initialParams.get('billing') === 'success'
          if (oauthCode || oauthState || oauthError || billingSuccess) {
            try {
              history.replaceState({}, '', getCanonicalRedirectUri())
            } catch {
              // Ignore History API errors in restricted browsing contexts.
            }
          }

          try {
            const providersResp = await fetch('/v1/auth/providers')
            if (providersResp.ok) {
              const providers = await providersResp.json()
              if (providers.google) btnGoogle.classList.remove('hidden')
              if (providers.apple) btnApple.classList.remove('hidden')
              if (!providers.google && !providers.apple) {
                noProvidersMsg.classList.remove('hidden')
              }
            }
          } catch {
            // Keep default state on transient network failure.
          }

          await handleOAuthCallbackIfPresent({
            code: oauthCode,
            state: oauthState,
            err: oauthError,
          })
          if (loadSession()) {
            try {
              let account = await refreshAccount()
              if (billingSuccess) {
                if (account.entitlement && account.entitlement.state === 'active') {
                  setFeedback(
                    'rem Premium is active! Return to rem on Desktop or iPhone — sync activates automatically.',
                    'success',
                  )
                } else {
                  setFeedback(
                    'Payment received! Updating your rem Premium status…',
                    'success',
                  )
                  for (let attempt = 0; attempt < 4; attempt++) {
                    await new Promise((r) => setTimeout(r, 1500))
                    account = await refreshAccount()
                    if (account.entitlement && account.entitlement.state === 'active') {
                      setFeedback(
                        'rem Premium is active! Return to rem on Desktop or iPhone — sync activates automatically.',
                        'success',
                      )
                      break
                    }
                  }
                }
              }
            } catch (err) {
              setFeedback(err instanceof Error ? err.message : 'Could not load account.', 'error')
            }
          } else {
            renderSignedOut()
            if (billingSuccess) {
              setFeedback(
                'Thank you for subscribing to rem Premium! Return to rem on Desktop or iPhone — Cloud Sync will activate automatically.',
                'success',
              )
            }
          }
        })()
      })()
    `
}

function buildCloudPageHtml(trialDays: number, priceDisplay: string, scriptBody: string): string {
  const safePrice = escapeHtml(priceDisplay)
  return `<!doctype html>
<html lang="en">
  <head>
    <meta charset="UTF-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1.0" />
    <meta
      name="description"
      content="rem Premium — optional real-time Cloud Sync for rem across Mac, Windows, Linux, and iPhone with fast new-device setup and 500 MB media storage for images, Image Occlusion diagrams, and audio. Start a ${trialDays}-day free trial with no card required, or keep local study and self-hosting free forever."
    />
    <meta name="theme-color" content="#f8f7f4" />
    <title>rem Premium — Cloud Sync across all your devices</title>
    <style>
      :root {
        --bg: #f8f7f4;
        --surface: #ffffff;
        --surface-alt: #eeece7;
        --ink: #1c1917;
        --muted: #6f6965;
        --faint: #99928c;
        --line: #dedbd5;
        --line-soft: #eae8e3;
        --purple: #5a47e8;
        --purple-dark: #4937d0;
        --green: #20875a;
        --green-bg: rgba(32, 135, 90, 0.1);
        --amber: #b45309;
        --amber-bg: rgba(180, 83, 9, 0.1);
        --danger: #b42318;
        --sans: -apple-system, BlinkMacSystemFont, 'Segoe UI', Helvetica, Arial, sans-serif;
        --serif: Georgia, 'Times New Roman', serif;
        --mono: ui-monospace, 'SFMono-Regular', Menlo, Consolas, monospace;
        color-scheme: light;
      }

      * {
        box-sizing: border-box;
      }

      body {
        margin: 0;
        min-width: 320px;
        background: var(--bg);
        color: var(--ink);
        font-family: var(--sans);
        font-size: 16px;
        line-height: 1.6;
        -webkit-font-smoothing: antialiased;
      }

      a {
        color: inherit;
        text-decoration: none;
      }

      code {
        padding: 1px 6px;
        border: 1px solid var(--line);
        border-radius: 5px;
        background: var(--bg);
        color: var(--ink);
        font-family: var(--mono);
        font-size: 0.88em;
      }

      .shell {
        width: min(1080px, calc(100% - 40px));
        margin-inline: auto;
      }

      .site-header {
        border-bottom: 1px solid var(--line);
        background: rgba(248, 247, 244, 0.9);
      }

      .nav {
        display: flex;
        align-items: center;
        justify-content: space-between;
        min-height: 68px;
        gap: 20px;
      }

      .brand {
        display: inline-flex;
        align-items: center;
        gap: 8px;
        font-size: 20px;
        font-weight: 700;
        letter-spacing: -0.04em;
      }

      .brand-dot {
        width: 6px;
        height: 6px;
        border-radius: 999px;
        background: var(--purple);
      }

      .nav-links {
        display: flex;
        align-items: center;
        gap: 24px;
        color: var(--muted);
        font-size: 14px;
        font-weight: 500;
      }

      .nav-links a:hover {
        color: var(--purple);
      }

      .hero {
        display: grid;
        grid-template-columns: minmax(0, 1.05fr) minmax(320px, 0.95fr);
        align-items: start;
        gap: 64px;
        padding-block: 76px 96px;
      }

      .eyebrow {
        display: flex;
        align-items: center;
        gap: 10px;
        margin: 0 0 20px;
        color: var(--purple);
        font-family: var(--mono);
        font-size: 11px;
        letter-spacing: 0.1em;
        text-transform: uppercase;
      }

      .eyebrow span {
        width: 18px;
        height: 1px;
        background: currentColor;
      }

      h1,
      h2 {
        margin: 0;
        font-family: var(--serif);
        font-weight: 400;
        line-height: 1.04;
        letter-spacing: -0.03em;
      }

      h1 {
        font-size: clamp(44px, 5vw, 66px);
      }

      h1 em,
      h2 em {
        color: var(--purple);
        font-style: italic;
      }

      .lede {
        margin: 24px 0 0;
        max-width: 540px;
        color: var(--muted);
        font-size: 17px;
        line-height: 1.68;
      }

      .highlights {
        display: grid;
        gap: 10px;
        margin: 28px 0 0;
        padding: 0;
        list-style: none;
        color: #4f4a46;
        font-size: 14px;
      }

      .highlights li {
        display: flex;
        align-items: baseline;
        gap: 10px;
      }

      .highlights span {
        color: var(--purple);
        font-weight: 700;
      }

      .card {
        padding: 34px;
        border: 1px solid var(--line);
        border-radius: 14px;
        background: var(--surface);
        box-shadow: 0 20px 50px rgba(31, 26, 55, 0.08), 0 2px 8px rgba(31, 26, 55, 0.04);
      }

      .card-kicker {
        margin: 0 0 10px;
        color: var(--purple);
        font-family: var(--mono);
        font-size: 10px;
        letter-spacing: 0.1em;
        text-transform: uppercase;
      }

      .card h2 {
        font-size: 32px;
      }

      .card-desc {
        margin: 12px 0 0;
        color: var(--muted);
        font-size: 14px;
        line-height: 1.65;
      }

      .card-desc-flush {
        margin-top: 0;
      }

      .stack {
        display: grid;
        gap: 12px;
        margin-top: 22px;
      }

      .account-bar {
        display: flex;
        align-items: center;
        justify-content: space-between;
        gap: 12px;
        padding: 12px 14px;
        border: 1px solid var(--line-soft);
        border-radius: 10px;
        background: var(--bg);
      }

      .account-email {
        font-size: 13px;
        font-weight: 600;
        overflow: hidden;
        text-overflow: ellipsis;
        white-space: nowrap;
      }

      .badge {
        display: inline-flex;
        align-items: center;
        padding: 3px 9px;
        border-radius: 999px;
        font-size: 11px;
        font-weight: 600;
        white-space: nowrap;
      }

      .badge.is-ok {
        color: var(--green);
        background: var(--green-bg);
      }

      .badge.is-warn {
        color: var(--amber);
        background: var(--amber-bg);
      }

      .badge.is-neutral {
        color: var(--muted);
        background: var(--surface-alt);
      }

      .field {
        display: grid;
        gap: 6px;
      }

      .field label {
        font-size: 13px;
        font-weight: 600;
      }

      .inline-form {
        display: flex;
        gap: 8px;
      }

      .field input {
        width: 100%;
        min-height: 44px;
        padding: 0 14px;
        border: 1px solid var(--line);
        border-radius: 8px;
        background: var(--bg);
        color: var(--ink);
        font-family: var(--mono);
        font-size: 14px;
        letter-spacing: 0.04em;
        text-transform: uppercase;
      }

      .field input:focus {
        outline: none;
        border-color: var(--purple);
        background: var(--surface);
        box-shadow: 0 0 0 3px rgba(90, 71, 232, 0.14);
      }

      .btn {
        display: inline-flex;
        align-items: center;
        justify-content: center;
        width: 100%;
        min-height: 44px;
        padding: 0 18px;
        border: 0;
        border-radius: 8px;
        background: var(--purple);
        color: #fff;
        font: inherit;
        font-size: 14px;
        font-weight: 600;
        cursor: pointer;
        box-shadow: 0 8px 20px rgba(90, 71, 232, 0.2);
      }

      .btn:hover {
        background: var(--purple-dark);
      }

      .btn:disabled {
        opacity: 0.65;
        cursor: wait;
      }

      .btn-secondary {
        background: var(--surface);
        color: var(--ink);
        border: 1px solid var(--line);
        box-shadow: none;
      }

      .btn-secondary:hover {
        background: var(--bg);
      }

      .btn-compact {
        width: auto;
        white-space: nowrap;
      }

      .btn-link {
        background: transparent;
        color: var(--muted);
        border: 0;
        box-shadow: none;
        min-height: 32px;
        width: auto;
        padding: 0 4px;
        font-size: 13px;
        font-weight: 500;
        justify-self: start;
      }

      .btn-link:hover {
        background: transparent;
        color: var(--ink);
        text-decoration: underline;
      }

      .account-actions {
        display: flex;
        align-items: center;
        justify-content: space-between;
        gap: 12px;
      }

      .btn-danger-link {
        color: var(--danger);
      }

      .btn-danger-link:hover {
        color: var(--danger);
      }

      .danger-box {
        display: grid;
        gap: 10px;
        padding: 14px;
        border: 1px solid rgba(180, 35, 24, 0.3);
        border-radius: 10px;
        background: rgba(180, 35, 24, 0.04);
      }

      .danger-title {
        margin: 0;
        color: var(--danger);
        font-size: 13px;
        font-weight: 700;
      }

      .danger-desc {
        margin: 0;
        color: var(--muted);
        font-size: 12.5px;
        line-height: 1.55;
      }

      .danger-actions {
        display: flex;
        gap: 8px;
      }

      .btn-danger {
        background: var(--danger);
        color: #fff;
        box-shadow: none;
      }

      .btn-danger:hover {
        background: #912018;
      }

      .btn-danger:disabled {
        opacity: 0.45;
        cursor: not-allowed;
      }

      .divider {
        height: 1px;
        background: var(--line-soft);
        margin: 6px 0;
      }

      .feedback {
        margin: 0;
        min-height: 1.4em;
        font-size: 13px;
        line-height: 1.5;
      }

      .feedback.is-success {
        color: var(--green);
      }

      .feedback.is-error {
        color: var(--danger);
      }

      .footnote {
        margin: 18px 0 0;
        padding-top: 16px;
        border-top: 1px solid var(--line-soft);
        color: var(--muted);
        font-size: 12px;
        line-height: 1.6;
      }

      .hidden {
        display: none !important;
      }

      .modes {
        padding-block: 84px;
        border-top: 1px solid var(--line);
        background: var(--surface-alt);
      }

      .modes-head {
        max-width: 620px;
        margin: 0 auto 48px;
        text-align: center;
      }

      .modes-head .eyebrow {
        justify-content: center;
      }

      .modes-head h2 {
        font-size: clamp(36px, 4vw, 50px);
      }

      .modes-head p:last-child {
        margin: 16px 0 0;
        color: var(--muted);
        font-size: 15px;
      }

      .compare {
        display: grid;
        grid-template-columns: repeat(3, 1fr);
        gap: 20px;
      }

      .compare article {
        display: flex;
        flex-direction: column;
        padding: 28px;
        border: 1px solid var(--line);
        border-radius: 12px;
        background: rgba(255, 255, 255, 0.74);
      }

      .compare article.is-featured {
        border-color: rgba(90, 71, 232, 0.35);
        background: var(--surface);
        box-shadow: 0 12px 30px rgba(90, 71, 232, 0.08);
      }

      .tier-label {
        margin: 0 0 12px;
        color: var(--faint);
        font-family: var(--mono);
        font-size: 10px;
        letter-spacing: 0.08em;
        text-transform: uppercase;
      }

      .compare article.is-featured .tier-label {
        color: var(--purple);
      }

      .compare h3 {
        margin: 0 0 10px;
        font-size: 18px;
      }

      .compare article > p:not(.tier-label) {
        margin: 0 0 22px;
        color: var(--muted);
        font-size: 14px;
        line-height: 1.65;
        flex: 1;
      }

      .tier-link {
        color: var(--purple);
        font-size: 13px;
        font-weight: 600;
      }

      .tier-link:hover {
        text-decoration: underline;
        text-underline-offset: 3px;
      }

      footer {
        border-top: 1px solid var(--line);
        padding-block: 28px;
        color: var(--muted);
        font-size: 12px;
      }

      .footer-inner {
        display: flex;
        flex-wrap: wrap;
        align-items: center;
        justify-content: space-between;
        gap: 16px;
      }

      .footer-links {
        display: flex;
        flex-wrap: wrap;
        gap: 20px;
      }

      .footer-links a:hover {
        color: var(--purple);
      }

      @media (max-width: 860px) {
        .hero {
          grid-template-columns: 1fr;
          gap: 40px;
          padding-block: 52px 72px;
        }

        .compare {
          grid-template-columns: 1fr;
        }
      }
    </style>
  </head>
  <body>
    <header class="site-header">
      <nav class="nav shell" aria-label="Main navigation">
        <a class="brand" href="https://shettyh.github.io/rem/">
          <span>rem</span>
          <span class="brand-dot" aria-hidden="true"></span>
        </a>
        <div class="nav-links">
          <a href="https://shettyh.github.io/rem/">Website</a>
          <a href="https://github.com/shettyh/rem/tree/main/sync-server">Self-host</a>
          <a href="https://github.com/shettyh/rem">GitHub</a>
        </div>
      </nav>
    </header>

    <main>
      <section class="hero shell">
        <div>
          <p class="eyebrow"><span></span> rem Premium · ${trialDays}-day free trial</p>
          <h1>Sync everywhere.<br /><em>Keep owning your data.</em></h1>
          <p class="lede">
            All local study features and self-hosting stay free forever. rem Premium (${safePrice})
            unlocks live Cloud Sync across Mac, Windows, Linux, iPhone, and Android — with instant
            device updates, fast new-device setup, and cloud media storage — while supporting
            development.
          </p>
          <ul class="highlights">
            <li><span>✓</span> Optional ${trialDays}-day free trial with no card required</li>
            <li><span>✓</span> Live cross-device sync with automatic, conflict-free merges</li>
            <li><span>✓</span> Fast new-device setup even for large Anki-imported collections</li>
            <li><span>✓</span> Sync images, Image Occlusion diagrams, and audio clips (500 MB media storage)</li>
            <li><span>✓</span> Isolated per-account cloud storage — sign out or delete cloud data anytime without touching local decks</li>
          </ul>
        </div>

        <div class="card" id="account-card">
          <p class="card-kicker">Account &amp; billing</p>
          <h2 id="card-title">Manage rem Premium</h2>
          <p class="card-desc" id="card-desc">
            Sign in to start your ${trialDays}-day free trial, subscribe, or check your rem Premium
            status. Changes unlock all your devices automatically.
          </p>

          <div id="signed-out-panel" class="stack">
            <button type="button" class="btn hidden" id="btn-google">Continue with Google</button>
            <button type="button" class="btn btn-secondary hidden" id="btn-apple">
              Continue with Apple
            </button>
            <p class="card-desc hidden" id="no-providers-msg">
              Sign-in providers are not configured on this server.
            </p>
          </div>

          <div id="signed-in-panel" class="stack hidden">
            <div class="account-bar">
              <span class="account-email" id="account-email"></span>
              <span class="badge is-neutral" id="status-badge">Loading…</span>
            </div>

            <p class="card-desc card-desc-flush" id="status-detail"></p>

            <button type="button" class="btn hidden" id="btn-start-trial">
              Start ${trialDays}-day free trial
            </button>

            <button type="button" class="btn btn-secondary hidden" id="btn-subscribe-polar">
              Upgrade to Premium — ${safePrice}
            </button>

            <button type="button" class="btn btn-secondary hidden" id="btn-manage-billing">
              Manage billing ↗
            </button>

            <div class="divider"></div>
            <div class="account-actions">
              <button type="button" class="btn btn-link" id="btn-sign-out">Sign out</button>
              <button type="button" class="btn btn-link btn-danger-link" id="btn-delete-account">
                Delete cloud account
              </button>
            </div>

            <div id="delete-confirm-box" class="danger-box hidden">
              <p class="danger-title">Permanently delete your cloud account?</p>
              <p class="danger-desc">
                This permanently deletes all synced decks, cards, review history, and cloud media
                from the server and stops renewing any active web or Google Play subscription. Your
                local cards on your devices remain untouched. Type <code>DELETE</code> to confirm.
              </p>
              <div class="field">
                <label for="delete-confirm-input">Type DELETE to confirm</label>
                <input
                  type="text"
                  id="delete-confirm-input"
                  autocomplete="off"
                  spellcheck="false"
                  placeholder="DELETE"
                />
              </div>
              <div class="danger-actions">
                <button type="button" class="btn btn-danger" id="btn-confirm-delete" disabled>
                  Permanently delete account
                </button>
                <button type="button" class="btn btn-secondary btn-compact" id="btn-cancel-delete">
                  Cancel
                </button>
              </div>
            </div>
          </div>

          <p class="feedback" id="account-feedback" role="status" aria-live="polite"></p>

          <p class="footnote">
            After starting a trial or subscribing here, return to <strong>rem</strong> on Desktop,
            iPhone, or Android — sync activates automatically (or choose <strong>Check access</strong>
            in Settings).
          </p>
        </div>
      </section>

      <section class="modes">
        <div class="shell">
          <div class="modes-head">
            <p class="eyebrow">No lock-in</p>
            <h2>Three ways to <em>run rem.</em></h2>
            <p>
              Every copy of rem ships with the same local engine and configurable sync server URL.
              No study features are locked behind a subscription.
            </p>
          </div>

          <div class="compare">
            <article>
              <p class="tier-label">Default · Free forever</p>
              <h3>Local only</h3>
              <p>
                No account required. Your decks, FSRS-7 reviews, Image Occlusion cards, drafts, and
                media stay safely on your device with Anki <code>.apkg</code> &amp;
                <code>.colpkg</code> import and portable JSON export.
              </p>
              <a class="tier-link" href="https://shettyh.github.io/rem/#install">
                Download rem →
              </a>
            </article>

            <article class="is-featured">
              <p class="tier-label">Optional · ${trialDays}-day free trial, then ${safePrice}</p>
              <h3>rem Premium</h3>
              <p>
                Zero-setup live Cloud Sync across Mac, Windows, Linux, and iPhone — instant updates
                between devices, fast new-device setup, and 500 MB media storage for images, Image
                Occlusion diagrams, and audio. Free ${trialDays}-day trial with no card required,
                then ${safePrice}.
              </p>
              <a class="tier-link" href="#account-card">Start free trial ↑</a>
            </article>

            <article>
              <p class="tier-label">Open source · Apache-2.0</p>
              <h3>Self-hosted</h3>
              <p>
                Deploy the exact same open-source Cloudflare Workers sync server to your own
                account for free and enter its URL in Settings.
              </p>
              <a
                class="tier-link"
                href="https://github.com/shettyh/rem/tree/main/sync-server#byo-cloudflare-deployment"
              >
                Self-hosting guide →
              </a>
            </article>
          </div>
        </div>
      </section>
    </main>

    <footer>
      <div class="shell footer-inner">
        <span>rem — local-first spaced repetition for durable memory.</span>
        <div class="footer-links">
          <a href="https://shettyh.github.io/rem/">Home</a>
          <a href="https://apps.apple.com/app/rem-spaced-repetition/id6837915213">App Store</a>
          <a href="https://github.com/shettyh/rem/blob/main/docs/cli.md">CLI docs</a>
          <a href="https://github.com/shettyh/rem/tree/main/sync-server">Self-host sync</a>
          <a href="https://github.com/shettyh/rem/blob/main/LICENSE">Apache-2.0</a>
        </div>
      </div>
    </footer>

    <script>${scriptBody}</script>
  </body>
</html>
`
}

export async function renderCloudPage(env?: Env): Promise<Response> {
  const trialDays = env ? getTrialDays(env) : 30
  const priceDisplay = env ? getPriceDisplay(env) : '$5/year'
  const scriptBody = buildCloudPageScript(trialDays, priceDisplay)
  const html = buildCloudPageHtml(trialDays, priceDisplay, scriptBody)
  const styleOpen = '<style>'
  const styleStart = html.indexOf(styleOpen) + styleOpen.length
  const styleEnd = html.indexOf('</style>', styleStart)
  const styleBody = html.slice(styleStart, styleEnd)
  const [scriptHash, styleHash] = await Promise.all([
    sha256Base64(scriptBody),
    sha256Base64(styleBody),
  ])
  const csp =
    `default-src 'none'; style-src 'sha256-${styleHash}'; script-src 'sha256-${scriptHash}'; ` +
    `connect-src 'self'; img-src 'self' data:; form-action 'none'; base-uri 'none'; frame-ancestors 'none'`

  const response = new Response(html, {
    status: 200,
    headers: {
      'Content-Type': 'text/html; charset=utf-8',
    },
  })

  return applySecurityHeaders(response, {
    csp,
    frameOptions: 'DENY',
    noStore: true,
  })
}
