# Gemini Legacy iOS

A native Gemini AI client for **jailbroken iPad 4** (armv7, iOS 10.x) that reuses authentication from installed Google apps (YouTube, Google Drive) to talk directly to Gemini's web backend — no API key required.

## How It Works

```
┌─────────────────┐     ┌──────────────────────┐     ┌───────────────────────┐
│  YouTube/Drive   │     │  accounts.google.com  │     │  gemini.google.com    │
│  Keychain SSO    │────▶│  OAuthLogin +         │────▶│  /app → SNlM0e        │
│  (ya29.* token)  │     │  MergeSession         │     │  StreamGenerate       │
└─────────────────┘     └──────────────────────┘     └───────────────────────┘
      Step 1                   Step 2                       Step 3
  Extract shared          Mint .google.com             Bootstrap session
  OAuth token             session cookies              & chat with Gemini
```

Google's iOS apps share a long-lived SSO OAuth token in a shared Keychain Access Group (`EQHXZ8M8AV.com.google.common.SSO`). On a jailbroken iPad, we sign our binary with that entitlement, extract the token, and convert it to Gemini web session cookies using Google's own `OAuthLogin` → `MergeSession` flow — the same mechanism their apps use internally.

## Project Structure

```
├── Makefile                            # Theos build (both CLI tools)
├── control                             # Debian package metadata
├── entitlements.plist                  # Keychain access entitlement
├── Resources/Info.plist                # App bundle metadata
└── Sources/
    ├── Auth/
    │   ├── GLKeychainExtractor.h/m     # Reads Google SSO tokens from keychain
    │   ├── GLOAuthBridge.h/m           # OAuthLogin + MergeSession cookie minting
    │   └── GLAuthManager.h/m          # Top-level auth coordinator + auto-refresh
    ├── Transport/
    │   ├── GLGeminiSession.h/m        # SNlM0e bootstrap + SAPISIDHASH
    │   └── GLGeminiTransport.h/m      # StreamGenerate requests + response parsing
    ├── Models/
    │   ├── GLMessage.h/m              # Single chat message
    │   └── GLConversation.h/m         # Multi-turn conversation state
    └── Tools/
        ├── gl_auth_test.m             # CLI: test auth pipeline
        └── gl_chat_test.m             # CLI: test chat transport
```

## Building

### Prerequisites

- **Theos** installed (on macOS/Linux, or directly on the iPad via Cydia)
- **iOS 10.3 SDK** in `$THEOS/sdks/` (modern Xcode no longer ships armv7 SDKs)
- **ldid** for code signing with entitlements

### Build both test tools

```bash
make
"$THEOS/bin/ldid" -Sentitlements.plist .theos/obj/debug/gl_auth_test
"$THEOS/bin/ldid" -Sentitlements.plist .theos/obj/debug/gl_chat_test
```

### Deploy to iPad

```bash
ssh root@<iPad-IP>
rm -f /usr/local/bin/gl_auth_test /usr/local/bin/gl_chat_test
exit
scp .theos/obj/debug/gl_auth_test .theos/obj/debug/gl_chat_test root@<iPad-IP>:/usr/local/bin/
ssh root@<iPad-IP>
chmod +x /usr/local/bin/gl_auth_test /usr/local/bin/gl_chat_test
gl_auth_test          # Test auth pipeline first
gl_chat_test          # Then test chat transport
```

## Testing the Auth Pipeline

See [TESTING.md](TESTING.md) for detailed step-by-step verification instructions.

Quick start:
```bash
# 1. Test TLS connectivity
gl_auth_test --test-tls

# 2. Dump keychain to see what Google tokens are available
gl_auth_test --dump-keychain

# 3. Run the full auth pipeline
gl_auth_test

# 4. Send a test prompt to Gemini
gl_chat_test "What is 2+2?"

# 5. Interactive multi-turn chat
gl_chat_test --multi
```

## Architecture Notes

| Component | Role |
|-----------|------|
| `GLKeychainExtractor` | Reads `EQHXZ8M8AV.com.google.common.SSO` keychain group |
| `GLOAuthBridge` | `OAuthLogin?issueuberauth=1` → `MergeSession` → cookies |
| `GLGeminiSession` | Fetches `/app`, extracts `SNlM0e`, computes `SAPISIDHASH` |
| `GLAuthManager` | Orchestrates auth pipeline + auto-refresh on failure |
| `GLGeminiTransport` | Builds `f.req`, POSTs to `StreamGenerate`, parses response |
| `GLConversation` | Tracks `conversation_id`/`response_id`/`choice_id` for multi-turn |

### Cookie Auto-Refresh

The transport layer handles cookie expiration transparently:

1. **Proactive**: If the session is >15 min old, re-bootstraps SNlM0e before sending
2. **Reactive**: On HTTP 401/403 or auth-redirect responses, triggers full cookie refresh (OAuthLogin → MergeSession → SNlM0e) and retries the request
3. **Configurable**: `maxAuthRetries` controls how many times to retry (default: 1)

## Caveats

1. **Test OAuthLogin first**: Google may reject tokens from very old iOS client IDs. If `OAuthLogin` fails, the fallback is reading cookies from an installed Google app's `Cookies.binarycookies` file, or doing an in-app web login.

2. **Cookie rotation**: `__Secure-1PSIDTS` rotates every ~20–30 minutes. The auth manager automatically re-runs the OAuthLogin+MergeSession flow when SNlM0e extraction fails.

3. **GTS Root R1**: iOS 10 may not trust Google's current root CA. If TLS fails, install the GTS Root R1 certificate and enable it under Settings → General → About → Certificate Trust Settings.

## License

MIT
