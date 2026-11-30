/**
 * gl_auth_test — Standalone CLI tool to test the Gemini Legacy auth pipeline
 *
 * Run on a jailbroken iPad 4 via SSH or mTerminal:
 *
 *   ./gl_auth_test                  # Full auto pipeline (keychain → cookies → SNlM0e)
 *   ./gl_auth_test --dump-keychain  # Just dump all Google SSO keychain entries
 *   ./gl_auth_test --test-tls       # Just test TLS connectivity to gemini.google.com
 *   ./gl_auth_test --token TOKEN    # Use a manually-supplied access token
 *   ./gl_auth_test --cookies        # Skip token steps, test with existing cookies
 *
 * Exit codes:
 *   0 = success (all tested steps passed)
 *   1 = keychain extraction failed
 *   2 = OAuthLogin/MergeSession failed
 *   3 = SNlM0e bootstrap failed
 *   4 = TLS connectivity failed
 */

#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import "Auth/GLKeychainExtractor.h"
#import "Auth/GLOAuthBridge.h"
#import "Auth/GLAuthManager.h"
#import "Transport/GLGeminiSession.h"

// ─── Helpers ────────────────────────────────────────────────────────────────

static void printSeparator(NSString *title) {
    fprintf(stderr, "\n════════════════════════════════════════════════════════════\n");
    fprintf(stderr, "  %s\n", [title UTF8String]);
    fprintf(stderr, "════════════════════════════════════════════════════════════\n\n");
}

static void printOK(NSString *msg) {
    fprintf(stderr, "  ✓ %s\n", [msg UTF8String]);
}

static void printFail(NSString *msg) {
    fprintf(stderr, "  ✗ %s\n", [msg UTF8String]);
}

static void printInfo(NSString *msg) {
    fprintf(stderr, "  · %s\n", [msg UTF8String]);
}

// ─── TLS Test ───────────────────────────────────────────────────────────────

static int testTLS(void) {
    printSeparator(@"Step 0: TLS Connectivity Test");
    printInfo(@"Testing HTTPS connection to gemini.google.com...");

    __block int result = 4;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);

    NSURL *url = [NSURL URLWithString:@"https://gemini.google.com"];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.timeoutInterval = 15.0;

    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            if (error) {
                printFail([NSString stringWithFormat:@"TLS/connection error: %@",
                           error.localizedDescription]);
                if ([error.domain isEqualToString:NSURLErrorDomain] &&
                    (error.code == NSURLErrorServerCertificateUntrusted ||
                     error.code == NSURLErrorSecureConnectionFailed)) {
                    printInfo(@"→ The GTS Root R1 CA certificate may not be trusted.");
                    printInfo(@"→ Install it and enable under Settings → General → About → "
                              "Certificate Trust Settings.");
                }
                result = 4;
            } else {
                NSHTTPURLResponse *http = (NSHTTPURLResponse *)response;
                printOK([NSString stringWithFormat:@"Connected! HTTP %ld, %lu bytes",
                         (long)http.statusCode, (unsigned long)data.length]);
                printInfo([NSString stringWithFormat:@"TLS negotiation succeeded with %@",
                           http.URL.host]);
                result = 0;
            }
            dispatch_semaphore_signal(sem);
        }];
    [task resume];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
    return result;
}

// ─── Keychain Dump ──────────────────────────────────────────────────────────

static int dumpKeychain(void) {
    printSeparator(@"Keychain Dump: EQHXZ8M8AV.com.google.common.SSO");

    NSArray<NSDictionary *> *items = [GLKeychainExtractor dumpAllSSOKeychainItems];

    if (items.count == 0) {
        printFail(@"No items found in Google SSO keychain group.");
        printInfo(@"Possible causes:");
        printInfo(@"  1. No Google app (YouTube/Drive) is installed or signed in");
        printInfo(@"  2. Binary not signed with correct keychain-access-groups entitlement");
        printInfo(@"  3. Use `ldid -Sentitlements.plist gl_auth_test` to re-sign");
        return 1;
    }

    printOK([NSString stringWithFormat:@"Found %lu keychain entries", (unsigned long)items.count]);

    for (NSUInteger i = 0; i < items.count; i++) {
        NSDictionary *item = items[i];
        fprintf(stderr, "\n  ── Entry %lu ──\n", (unsigned long)(i + 1));

        NSString *account = item[@"account"];
        NSString *service = item[@"service"];
        NSString *token   = item[@"token"];

        if (service) printInfo([NSString stringWithFormat:@"Service:  %@", service]);
        if (account) printInfo([NSString stringWithFormat:@"Account:  %@", account]);
        if (token) {
            // Truncate token for display
            NSString *preview = token.length > 40
                ? [NSString stringWithFormat:@"%@...(%lu chars)",
                   [token substringToIndex:40], (unsigned long)token.length]
                : token;
            printInfo([NSString stringWithFormat:@"Token:    %@", preview]);
        }

        if (item[@"json"]) {
            printInfo(@"JSON data: (structured payload present)");
        }
    }

    return 0;
}

// ─── Full Pipeline Test ─────────────────────────────────────────────────────

static int testFullPipeline(NSString *manualToken) {
    __block int exitCode = 0;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);

    // ── Step 1: Keychain extraction ──
    printSeparator(@"Step 1: Keychain SSO Token Extraction");

    NSString *accessToken = manualToken;
    NSString *refreshToken = nil;
    NSString *clientID = nil;

    if (accessToken) {
        printInfo([NSString stringWithFormat:@"Using manually-supplied token (%lu chars)",
                   (unsigned long)accessToken.length]);
    } else {
        accessToken  = [GLKeychainExtractor extractAccessToken];
        refreshToken = [GLKeychainExtractor extractRefreshToken];
        clientID     = [GLKeychainExtractor extractClientID];

        if (accessToken) {
            printOK([NSString stringWithFormat:@"Access token extracted (%lu chars)",
                     (unsigned long)accessToken.length]);
            if ([accessToken hasPrefix:@"ya29."]) {
                printInfo(@"Token format: ya29.* (standard Google OAuth access token)");
            }
        } else {
            printFail(@"No access token found in keychain.");
        }

        if (refreshToken) {
            printOK([NSString stringWithFormat:@"Refresh token found (%lu chars)",
                     (unsigned long)refreshToken.length]);
        } else {
            printInfo(@"No refresh token found (not critical if access token works)");
        }

        if (clientID) {
            printOK([NSString stringWithFormat:@"Client ID: %@", clientID]);
        }
    }

    if (!accessToken) {
        // Try to refresh
        if (refreshToken && clientID) {
            printInfo(@"Attempting token refresh...");

            [GLOAuthBridge refreshTokenAndMintCookies:refreshToken clientID:clientID
                completion:^(BOOL success, NSError *error) {
                    if (success) {
                        printOK(@"Token refreshed and cookies minted in one step!");
                    } else {
                        printFail([NSString stringWithFormat:@"Token refresh failed: %@",
                                   error.localizedDescription]);
                    }
                    dispatch_semaphore_signal(sem);
                }];
            dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC));

            if ([GLOAuthBridge hasValidGeminiCookies]) {
                goto step3;
            }
        }

        printFail(@"Cannot proceed without an access token.");
        printInfo(@"Try: ./gl_auth_test --dump-keychain to see what's in the keychain");
        printInfo(@"  or: ./gl_auth_test --token YOUR_TOKEN to supply one manually");
        return 1;
    }

    { // ── Step 2: OAuthLogin + MergeSession ──
    printSeparator(@"Step 2: OAuthLogin → MergeSession (Cookie Minting)");
    printInfo(@"Calling accounts.google.com/OAuthLogin?issueuberauth=1 ...");

    [GLOAuthBridge mintCookiesWithAccessToken:accessToken completion:^(BOOL success, NSError *error) {
        if (success) {
            printOK(@"Cookie minting succeeded!");
        } else {
            printFail([NSString stringWithFormat:@"Cookie minting failed: %@",
                       error.localizedDescription]);
            exitCode = 2;
        }
        dispatch_semaphore_signal(sem);
    }];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC));

    if (exitCode != 0) {
        printInfo(@"Falling back to /var/mobile/Library/Cookies/Cookies.binarycookies...");
        if ([GLOAuthBridge loadSystemGoogleCookies]) {
            printOK(@"Loaded Google session cookies from system binarycookies!");
            exitCode = 0;
        } else {
            return exitCode;
        }
    }

    // Verify cookies
    printInfo(@"Checking cookie jar...");
    NSHTTPCookieStorage *jar = [NSHTTPCookieStorage sharedHTTPCookieStorage];
    NSArray *cookieNames = @[@"__Secure-1PSID", @"__Secure-1PSIDTS", @"SAPISID",
                             @"__Secure-1PSIDCC", @"SID", @"HSID", @"SSID"];
    for (NSString *name in cookieNames) {
        NSString *val = [GLOAuthBridge cookieValueForName:name];
        if (val) {
            printOK([NSString stringWithFormat:@"Cookie %-20s present (%lu chars)",
                     [name UTF8String], (unsigned long)val.length]);
        } else {
            if ([name isEqualToString:@"__Secure-1PSID"] || [name isEqualToString:@"SAPISID"]) {
                printFail([NSString stringWithFormat:@"Cookie %-20s MISSING (required!)", [name UTF8String]]);
            } else {
                printInfo([NSString stringWithFormat:@"Cookie %-20s not present (optional)", [name UTF8String]]);
            }
        }
    }

    if (![GLOAuthBridge hasValidGeminiCookies]) {
        printFail(@"Required cookies (__Secure-1PSID + SAPISID) not present.");
        return 2;
    }
    }

step3:
    // ── Step 3: SNlM0e Bootstrap ──
    printSeparator(@"Step 3: Gemini Session Bootstrap (SNlM0e)");
    printInfo(@"Fetching gemini.google.com/app with cookies...");

    GLGeminiSession *gemSession = [[GLGeminiSession alloc] init];
    [gemSession bootstrapWithCompletion:^(BOOL success, NSError *error) {
        if (success) {
            printOK(@"SNlM0e extracted successfully!");
            printInfo([NSString stringWithFormat:@"SNlM0e: %@... (%lu chars)",
                       [gemSession.snlm0e substringToIndex:MIN(24, gemSession.snlm0e.length)],
                       (unsigned long)gemSession.snlm0e.length]);
            if (gemSession.buildLabel) {
                printInfo([NSString stringWithFormat:@"Build label: %@", gemSession.buildLabel]);
            }

            // Test SAPISIDHASH computation
            NSString *sapisidHash = [gemSession computeSAPISIDHash];
            if (sapisidHash) {
                printOK([NSString stringWithFormat:@"SAPISIDHASH: %@",
                         [sapisidHash substringToIndex:MIN(50, sapisidHash.length)]]);
            }
        } else {
            printFail([NSString stringWithFormat:@"Bootstrap failed: %@",
                       error.localizedDescription]);
            exitCode = 3;
        }
        dispatch_semaphore_signal(sem);
    }];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC));

    return exitCode;
}

// ─── Cookie-Only Test ───────────────────────────────────────────────────────

static int testWithExistingCookies(void) {
    printSeparator(@"Testing with existing cookies (skipping token steps)");
    [GLOAuthBridge loadSystemGoogleCookies];

    if (![GLOAuthBridge hasValidGeminiCookies]) {
        printFail(@"No valid Gemini cookies found in the cookie jar.");
        printInfo(@"Run the full pipeline first, or inject cookies manually.");
        return 2;
    }

    printOK(@"Cookies present in jar. Testing SNlM0e bootstrap...");

    __block int result = 0;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);

    GLGeminiSession *session = [[GLGeminiSession alloc] init];
    [session bootstrapWithCompletion:^(BOOL success, NSError *error) {
        if (success) {
            printOK([NSString stringWithFormat:@"SNlM0e: %@... (%lu chars)",
                     [session.snlm0e substringToIndex:MIN(24, session.snlm0e.length)],
                     (unsigned long)session.snlm0e.length]);
        } else {
            printFail([NSString stringWithFormat:@"Bootstrap failed: %@",
                       error.localizedDescription]);
            result = 3;
        }
        dispatch_semaphore_signal(sem);
    }];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC));

    return result;
}

// ─── Main ───────────────────────────────────────────────────────────────────

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        fprintf(stderr, "\n  Gemini Legacy — Auth Pipeline Test Tool v0.1\n");
        fprintf(stderr, "  Target: iPad 4 (armv7), iOS 10.x, jailbroken\n");

        NSArray<NSString *> *args = [[NSProcessInfo processInfo] arguments];

        // Parse arguments
        BOOL doDumpKeychain = NO;
        BOOL doTestTLS = NO;
        BOOL doCookiesOnly = NO;
        NSString *manualToken = nil;
        NSString *manualPSID = nil;
        NSString *manualPSIDTS = nil;
        NSString *manualSAPISID = nil;
        NSString *manualCookieStr = nil;

        for (NSUInteger i = 1; i < args.count; i++) {
            NSString *arg = args[i];
            if ([arg isEqualToString:@"--dump-keychain"]) {
                doDumpKeychain = YES;
            } else if ([arg isEqualToString:@"--test-tls"]) {
                doTestTLS = YES;
            } else if ([arg isEqualToString:@"--cookies"]) {
                doCookiesOnly = YES;
            } else if ([arg isEqualToString:@"--token"] && i + 1 < args.count) {
                manualToken = args[++i];
            } else if ([arg isEqualToString:@"--psid"] && i + 1 < args.count) {
                manualPSID = args[++i];
            } else if ([arg isEqualToString:@"--psidts"] && i + 1 < args.count) {
                manualPSIDTS = args[++i];
            } else if ([arg isEqualToString:@"--sapisid"] && i + 1 < args.count) {
                manualSAPISID = args[++i];
            } else if ([arg isEqualToString:@"--cookie-str"] && i + 1 < args.count) {
                manualCookieStr = args[++i];
            } else if ([arg isEqualToString:@"--help"] || [arg isEqualToString:@"-h"]) {
                fprintf(stderr, "\nUsage: gl_auth_test [OPTIONS]\n\n");
                fprintf(stderr, "  (no args)          Full pipeline: keychain → cookies → SNlM0e\n");
                fprintf(stderr, "  --dump-keychain    Dump all Google SSO keychain entries\n");
                fprintf(stderr, "  --test-tls         Test TLS connectivity to gemini.google.com\n");
                fprintf(stderr, "  --token TOKEN      Use a manually-supplied OAuth access token\n");
                fprintf(stderr, "  --cookies          Skip token steps, test with existing cookies\n");
                fprintf(stderr, "  --help             Show this help\n\n");
                return 0;
            }
        }

        if (manualCookieStr) {
            [GLOAuthBridge saveCookieHeaderString:manualCookieStr];
            doCookiesOnly = YES;
        } else if (manualPSID && manualSAPISID) {
            [GLOAuthBridge saveManualCookiesWithPSID:manualPSID psidts:manualPSIDTS sapisid:manualSAPISID];
            doCookiesOnly = YES;
        }

        // Dispatch to requested mode
        if (doTestTLS) {
            return testTLS();
        }
        if (doDumpKeychain) {
            return dumpKeychain();
        }
        if (doCookiesOnly) {
            return testWithExistingCookies();
        }

        // Default: TLS test first, then full pipeline
        int tlsResult = testTLS();
        if (tlsResult != 0) {
            printFail(@"TLS test failed. Fix connectivity before continuing.");
            return tlsResult;
        }

        return testFullPipeline(manualToken);
    }
}
