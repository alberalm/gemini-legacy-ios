#import <Foundation/Foundation.h>

/**
 * GLOAuthBridge
 *
 * Converts a Google SSO OAuth access token into .google.com web session cookies
 * using Google's own OAuthLogin → MergeSession flow. This is the same mechanism
 * Google's own iOS apps use internally.
 *
 * Flow:
 *   1. GET /OAuthLogin?issueuberauth=1 with Bearer token → uberauth string
 *   2. GET /MergeSession?uberauth=...&continue=gemini.google.com → Set-Cookie
 *   3. Cookies (__Secure-1PSID, __Secure-1PSIDTS, SAPISID) land in NSHTTPCookieStorage
 */
@interface GLOAuthBridge : NSObject

typedef void(^GLOAuthBridgeCompletion)(BOOL success, NSError * _Nullable error);

/// Performs the full OAuthLogin + MergeSession flow to mint .google.com cookies.
/// On success, the cookies are stored in [NSHTTPCookieStorage sharedHTTPCookieStorage].
+ (void)mintCookiesWithAccessToken:(NSString *)accessToken
                        completion:(GLOAuthBridgeCompletion)completion;

/// Refreshes an expired access token using a refresh token and client ID,
/// then mints cookies from the new access token.
+ (void)refreshTokenAndMintCookies:(NSString *)refreshToken
                          clientID:(NSString *)clientID
                        completion:(GLOAuthBridgeCompletion)completion;

/// Checks if valid Gemini cookies are present in the shared cookie storage.
+ (BOOL)hasValidGeminiCookies;
+ (BOOL)loadSystemGoogleCookies;
+ (void)saveManualCookiesWithPSID:(NSString *)psid psidts:(NSString *)psidts sapisid:(NSString *)sapisid;
+ (void)saveCookieHeaderString:(NSString *)cookieHeader;

/// Returns the value of a specific cookie for .google.com, or nil.
+ (NSString *)cookieValueForName:(NSString *)name;

/// Clears all .google.com cookies from the shared storage.
+ (void)clearGoogleCookies;

@end
