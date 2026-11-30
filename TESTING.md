# Testing the Auth Pipeline

Step-by-step guide to verify each stage of the Gemini Legacy authentication pipeline on a jailbroken iPad 4.

---

## Prerequisites

Before you begin:

- [x] iPad 4 running iOS 10.x, jailbroken (e.g., via h3lix or doubleH3lix)
- [x] **YouTube** or **Google Drive** installed and **signed in** with a Google account
- [x] SSH access to the iPad (OpenSSH via Cydia), or mTerminal (/usr/sbin/sshd)
- [x] `gl_auth_test` binary built, signed with `ldid -Sentitlements.plist`, and copied to the iPad

---

## Step 0: TLS Connectivity

**What it tests:** Can iOS 10's TLS stack connect to `gemini.google.com`?

```bash
gl_auth_test --test-tls
```

**Expected output:**
```
  ✓ Connected! HTTP 200, XXXXX bytes
  · TLS negotiation succeeded with gemini.google.com
```

**If it fails (SSL/TLS handshake error):**

Google's servers now use the **GTS Root R1** CA. iOS 10 may not trust it out of the box.

1. Download the GTS Root R1 certificate:
   ```bash
   curl -O https://pki.goog/repo/certs/gtsr1.der
   ```
2. Transfer `gtsr1.der` to the iPad and open it in Safari or via email to trigger the install profile flow.
3. Go to **Settings → General → About → Certificate Trust Settings** and enable full trust for "GTS Root R1".
4. Re-run the TLS test.

---

## Step 1: Keychain Extraction

**What it tests:** Can we read Google's shared SSO tokens from the keychain?

```bash
gl_auth_test --dump-keychain
```

**Expected output:**
```
  ✓ Found N keychain entries
  ── Entry 1 ──
  · Service:  com.google.sso.optional.1.accessToken
  · Account:  user@gmail.com
  · Token:    ya29.a0AfH6SM...  (XXX chars)
```

**If it shows 0 entries:**

1. **Check entitlement signing:**
   ```bash
   ldid -e /usr/local/bin/gl_auth_test
   ```
   You should see `EQHXZ8M8AV.com.google.common.SSO` in the output.

2. **Check that a Google app is signed in:**
   Open YouTube or Google Drive and confirm you're logged in.

3. **Check the keychain group exists:**
   ```bash
   # Using keychain-dumper (install from Cydia)
   keychain-dumper -a | grep -i "google\|SSO"
   ```

**What to look for:**
- An entry with a `ya29.*` token = OAuth access token ✓
- An entry with a `1//*` token = refresh token ✓
- An `account` field with your email address ✓

---

## Step 2: Cookie Minting (OAuthLogin → MergeSession)

**What it tests:** Can we convert the SSO token into `.google.com` web cookies?

This is tested as part of the full pipeline:

```bash
gl_auth_test
```

Or with a manual token:

```bash
gl_auth_test --token "ya29.YOUR_ACCESS_TOKEN_HERE"
```

**Expected output:**
```
  Step 2: OAuthLogin → MergeSession (Cookie Minting)
  · Calling accounts.google.com/OAuthLogin?issueuberauth=1 ...
  ✓ Cookie minting succeeded!
  · Checking cookie jar...
  ✓ Cookie __Secure-1PSID       present (XXX chars)
  ✓ Cookie __Secure-1PSIDTS     present (XXX chars)
  ✓ Cookie SAPISID              present (XXX chars)
```

**If OAuthLogin fails (HTTP 403 or "token rejected"):**

This means Google's OAuthLogin endpoint doesn't accept tokens issued to the old YouTube/Drive iOS client ID. Workarounds:

### Fallback A: Extract cookies from an installed Google app

```bash
# Google apps store cookies in their app container
find /var/mobile/Containers/Data -name "Cookies.binarycookies" 2>/dev/null | grep -i google
```

Then use a binarycookies parser to extract `__Secure-1PSID` and `SAPISID`, and feed them to the app manually.

### Fallback B: In-app web login

A future version will include a `UIWebView`-based login at `accounts.google.com` that captures cookies directly.

---

## Step 3: SNlM0e Bootstrap

**What it tests:** Can we load `gemini.google.com/app` with our cookies and extract the CSRF token?

**Expected output:**
```
  Step 3: Gemini Session Bootstrap (SNlM0e)
  · Fetching gemini.google.com/app with cookies...
  ✓ SNlM0e extracted successfully!
  · SNlM0e: AFkGk8sN2zRl3G... (XX chars)
  · Build label: boq_assistant-bard-web-server_...
  ✓ SAPISIDHASH: SAPISIDHASH 1732820000_a3f2...
```

**If SNlM0e is missing:**

- **"Google returned a login page"** → Cookies didn't authenticate. The access token may have expired between Step 1 and Step 2. Re-run with a fresh `--token`.

- **"SNlM0e token not found in Gemini page HTML"** → The page loaded in guest/unauthenticated mode. Inspect the cookie jar:
  ```bash
  gl_auth_test --cookies
  ```

---

## Full Success Checklist

When all steps pass, the output looks like:

```
  Gemini Legacy — Auth Pipeline Test Tool v0.1
  Target: iPad 4 (armv7), iOS 10.x, jailbroken

════════════════════════════════════════════════════════════
  Step 0: TLS Connectivity Test
════════════════════════════════════════════════════════════

  · Testing HTTPS connection to gemini.google.com...
  ✓ Connected! HTTP 200, 125432 bytes

════════════════════════════════════════════════════════════
  Step 1: Keychain SSO Token Extraction
════════════════════════════════════════════════════════════

  ✓ Access token extracted (172 chars)
  · Token format: ya29.* (standard Google OAuth access token)
  ✓ Refresh token found (73 chars)
  ✓ Client ID: 755541669657-sv0bs09oo02lp0bssfdaqfg0ntq0d7qo.apps.googleusercontent.com

════════════════════════════════════════════════════════════
  Step 2: OAuthLogin → MergeSession (Cookie Minting)
════════════════════════════════════════════════════════════

  · Calling accounts.google.com/OAuthLogin?issueuberauth=1 ...
  ✓ Cookie minting succeeded!
  ✓ Cookie __Secure-1PSID       present (120 chars)
  ✓ Cookie __Secure-1PSIDTS     present (64 chars)
  ✓ Cookie SAPISID              present (34 chars)

════════════════════════════════════════════════════════════
  Step 3: Gemini Session Bootstrap (SNlM0e)
════════════════════════════════════════════════════════════

  · Fetching gemini.google.com/app with cookies...
  ✓ SNlM0e extracted successfully!
  · SNlM0e: AFkGk8sN2zRl3GqQ... (44 chars)
  · Build label: boq_assistant-bard-web-server_20241128.01_p0
  ✓ SAPISIDHASH: SAPISIDHASH 1732820000_a3f2b8c9d1e...
```

**Exit code 0** = you're ready to build the chat UI on top of this.

---

## Troubleshooting Quick Reference

| Symptom | Likely Cause | Fix |
|---------|-------------|-----|
| TLS handshake error | GTS Root R1 not trusted | Install & trust the root cert |
| 0 keychain entries | Missing entitlement | Re-sign with `ldid -Sentitlements.plist` |
| 0 keychain entries | No Google app signed in | Sign in to YouTube or Drive |
| OAuthLogin HTTP 403 | Old client ID rejected | Use Fallback A or B (see above) |
| SNlM0e missing | Cookies expired/invalid | Re-run full pipeline |
| SNlM0e missing after idle | PSIDTS rotation (~20 min) | Auto-refresh handles this in the app |
