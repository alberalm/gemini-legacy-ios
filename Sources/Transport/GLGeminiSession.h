#import <Foundation/Foundation.h>

/**
 * GLGeminiSession
 *
 * Manages the authenticated Gemini web session. The key job during auth is
 * bootstrapping: fetching gemini.google.com/app with the minted cookies and
 * extracting the SNlM0e CSRF token from the HTML. This validates that the
 * full auth pipeline actually works end-to-end.
 *
 * Also computes the SAPISIDHASH authorization header needed for chat requests.
 */
@interface GLGeminiSession : NSObject

/// The SNlM0e CSRF token extracted from gemini.google.com/app HTML.
@property (nonatomic, readonly, nullable) NSString *snlm0e;

/// The backend build label (bl parameter) scraped from the page.
@property (nonatomic, readonly, nullable) NSString *buildLabel;

/// Whether the session is currently valid (has a non-expired SNlM0e).
@property (nonatomic, readonly) BOOL isValid;

/// Timestamp of last successful bootstrap.
@property (nonatomic, readonly, nullable) NSDate *lastBootstrap;

/// Fetches gemini.google.com/app using the current cookie jar and extracts
/// SNlM0e + build label. This is the final auth validation step.
- (void)bootstrapWithCompletion:(void(^)(BOOL success, NSError * _Nullable error))completion;

/// Computes the SAPISIDHASH authorization header value for the current timestamp.
/// Format: SAPISIDHASH <unix_ts>_<SHA1(unix_ts + " " + SAPISID + " " + origin)>
- (nullable NSString *)computeSAPISIDHash;

/// Invalidates the current session (e.g., after a cookie rotation).
- (void)invalidate;

@end
