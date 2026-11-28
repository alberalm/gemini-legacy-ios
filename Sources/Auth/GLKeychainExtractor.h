#import <Foundation/Foundation.h>

/**
 * GLKeychainExtractor
 *
 * Reads Google's shared SSO OAuth tokens from the system keychain.
 * On a jailbroken device signed with the EQHXZ8M8AV.com.google.common.SSO
 * entitlement, this gives us access to the same tokens YouTube/Drive store.
 */
@interface GLKeychainExtractor : NSObject

/// Attempts to extract Google SSO access tokens from the shared keychain group.
/// Returns an array of dictionaries, each containing token data and metadata.
+ (NSArray<NSDictionary *> *)extractSSOTokens;

/// Returns the first valid access token string, or nil if none found.
+ (NSString *)extractAccessToken;

/// Returns the refresh token from the SSO keychain, or nil.
+ (NSString *)extractRefreshToken;

/// Returns the OAuth client_id associated with the stored token (extracted from
/// the installed Google app binary), or a known fallback.
+ (NSString *)extractClientID;

/// Dumps all keychain items in the Google SSO group for debugging.
+ (NSArray<NSDictionary *> *)dumpAllSSOKeychainItems;

@end
