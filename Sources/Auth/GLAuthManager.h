#import <Foundation/Foundation.h>

@class GLGeminiSession;

/**
 * GLAuthManager
 *
 * Top-level authentication coordinator. Handles the full pipeline:
 *   1. Extract SSO token from Google's shared keychain (via GLKeychainExtractor)
 *   2. Convert to .google.com cookies (via GLOAuthBridge)
 *   3. Bootstrap the Gemini session (SNlM0e token via GLGeminiSession)
 *   4. Automatically refresh cookies when they expire
 *
 * Also supports manual cookie injection and in-app login fallback.
 */

typedef NS_ENUM(NSInteger, GLAuthState) {
    GLAuthStateIdle,
    GLAuthStateExtractingToken,
    GLAuthStateMintingCookies,
    GLAuthStateBootstrappingSession,
    GLAuthStateAuthenticated,
    GLAuthStateFailed,
};

typedef void(^GLAuthCompletion)(BOOL success, NSError * _Nullable error);

@interface GLAuthManager : NSObject

@property (nonatomic, readonly) GLAuthState state;
@property (nonatomic, readonly, nullable) NSString *userEmail;
@property (nonatomic, readonly, nullable) NSError *lastError;

+ (instancetype)sharedManager;

/// Full automatic auth: Keychain → OAuthLogin → MergeSession → SNlM0e
- (void)authenticateWithCompletion:(GLAuthCompletion)completion;

/// Manual auth using an access token (e.g., pasted by user or from fallback)
- (void)authenticateWithAccessToken:(NSString *)accessToken
                         completion:(GLAuthCompletion)completion;

/// Manual auth using cookies pasted directly
- (void)authenticateWithPSID:(NSString *)psid
                      PSIDTS:(NSString *)psidts
                     SAPISID:(NSString *)sapisid
                  completion:(GLAuthCompletion)completion;

/// Re-mints cookies from the stored refresh token. Called automatically when
/// SNlM0e extraction fails or a request returns unauthenticated.
- (void)refreshAuthWithCompletion:(GLAuthCompletion)completion;

/// YES if we have stored credentials (keychain token or refresh token)
- (BOOL)hasStoredCredentials;

/// Clears all auth state and cookies
- (void)signOut;

/// The active Gemini session (available after successful auth)
@property (nonatomic, strong, readonly, nullable) GLGeminiSession *geminiSession;

@end
