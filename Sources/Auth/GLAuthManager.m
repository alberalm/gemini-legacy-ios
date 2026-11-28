#import "GLAuthManager.h"
#import "GLKeychainExtractor.h"
#import "GLOAuthBridge.h"
#import "Transport/GLGeminiSession.h"

static NSString *const kRefreshTokenKey = @"GLAuthManager_refreshToken";
static NSString *const kClientIDKey     = @"GLAuthManager_clientID";

@interface GLAuthManager ()
@property (nonatomic, readwrite) GLAuthState state;
@property (nonatomic, strong, readwrite) NSString *userEmail;
@property (nonatomic, strong, readwrite) NSError *lastError;
@property (nonatomic, strong, readwrite) GLGeminiSession *geminiSession;
@property (nonatomic, copy) NSString *cachedRefreshToken;
@property (nonatomic, copy) NSString *cachedClientID;
@end

@implementation GLAuthManager

+ (instancetype)sharedManager {
    static GLAuthManager *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[GLAuthManager alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _state = GLAuthStateIdle;
        _cachedRefreshToken = [[NSUserDefaults standardUserDefaults] stringForKey:kRefreshTokenKey];
        _cachedClientID = [[NSUserDefaults standardUserDefaults] stringForKey:kClientIDKey];
    }
    return self;
}

#pragma mark - Full Automatic Auth Pipeline

- (void)authenticateWithCompletion:(GLAuthCompletion)completion {
    self.state = GLAuthStateExtractingToken;
    self.lastError = nil;

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        // Step 1: Extract SSO token from Google's keychain
        NSString *accessToken = [GLKeychainExtractor extractAccessToken];
        NSString *refreshToken = [GLKeychainExtractor extractRefreshToken];
        NSString *clientID = [GLKeychainExtractor extractClientID];

        // Store refresh token for later use
        if (refreshToken) {
            self.cachedRefreshToken = refreshToken;
            [[NSUserDefaults standardUserDefaults] setObject:refreshToken forKey:kRefreshTokenKey];
        }
        if (clientID) {
            self.cachedClientID = clientID;
            [[NSUserDefaults standardUserDefaults] setObject:clientID forKey:kClientIDKey];
        }
        [[NSUserDefaults standardUserDefaults] synchronize];

        if (!accessToken && refreshToken && clientID) {
            // No access token but have refresh token — refresh first
            NSLog(@"[GLAuthManager] No access token, refreshing from stored refresh token");
            [self refreshAndBootstrapWithCompletion:completion];
            return;
        }

        if (!accessToken) {
            // Check if we already have valid cookies (from a previous session)
            if ([GLOAuthBridge hasValidGeminiCookies]) {
                NSLog(@"[GLAuthManager] No SSO token but existing cookies found. Trying bootstrap.");
                [self bootstrapSessionWithCompletion:completion];
                return;
            }

            self.state = GLAuthStateFailed;
            self.lastError = [NSError errorWithDomain:@"GLAuthManager" code:1
                userInfo:@{NSLocalizedDescriptionKey:
                    @"No Google SSO token found in keychain. Make sure YouTube or Google Drive "
                     "is installed and signed in, and that this app is signed with the correct "
                     "keychain-access-groups entitlement."}];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) completion(NO, self.lastError);
            });
            return;
        }

        NSLog(@"[GLAuthManager] Got access token (%lu chars), minting cookies...",
              (unsigned long)accessToken.length);

        // Step 2: Convert access token to .google.com cookies
        [self mintCookiesAndBootstrapWithToken:accessToken completion:completion];
    });
}

#pragma mark - Manual Auth Methods

- (void)authenticateWithAccessToken:(NSString *)accessToken
                         completion:(GLAuthCompletion)completion {
    self.state = GLAuthStateMintingCookies;
    self.lastError = nil;
    [self mintCookiesAndBootstrapWithToken:accessToken completion:completion];
}

- (void)authenticateWithPSID:(NSString *)psid
                      PSIDTS:(NSString *)psidts
                     SAPISID:(NSString *)sapisid
                  completion:(GLAuthCompletion)completion {
    self.state = GLAuthStateMintingCookies;
    self.lastError = nil;

    // Manually inject cookies into the shared storage
    NSDictionary *cookieDefaults = @{
        NSHTTPCookieDomain:  @".google.com",
        NSHTTPCookiePath:    @"/",
        NSHTTPCookieSecure:  @"TRUE",
    };

    NSArray *cookieSpecs = @[
        @{NSHTTPCookieName: @"__Secure-1PSID",   NSHTTPCookieValue: psid},
        @{NSHTTPCookieName: @"__Secure-1PSIDTS", NSHTTPCookieValue: psidts ?: @""},
        @{NSHTTPCookieName: @"SAPISID",          NSHTTPCookieValue: sapisid},
    ];

    NSHTTPCookieStorage *jar = [NSHTTPCookieStorage sharedHTTPCookieStorage];
    for (NSDictionary *spec in cookieSpecs) {
        NSMutableDictionary *props = [cookieDefaults mutableCopy];
        [props addEntriesFromDictionary:spec];
        NSHTTPCookie *cookie = [NSHTTPCookie cookieWithProperties:props];
        if (cookie) [jar setCookie:cookie];
    }

    [self bootstrapSessionWithCompletion:completion];
}

#pragma mark - Refresh

- (void)refreshAuthWithCompletion:(GLAuthCompletion)completion {
    NSLog(@"[GLAuthManager] Refreshing auth...");

    // Try 1: Use stored refresh token
    if (self.cachedRefreshToken && self.cachedClientID) {
        [self refreshAndBootstrapWithCompletion:completion];
        return;
    }

    // Try 2: Re-extract from keychain (token may have been refreshed by YouTube/Drive)
    [self authenticateWithCompletion:completion];
}

- (BOOL)hasStoredCredentials {
    // Check keychain
    NSString *token = [GLKeychainExtractor extractAccessToken];
    if (token) return YES;

    // Check stored refresh token
    if (self.cachedRefreshToken) return YES;

    // Check existing cookies
    if ([GLOAuthBridge hasValidGeminiCookies]) return YES;

    return NO;
}

- (void)signOut {
    self.state = GLAuthStateIdle;
    self.geminiSession = nil;
    self.userEmail = nil;
    self.lastError = nil;
    self.cachedRefreshToken = nil;
    self.cachedClientID = nil;

    [[NSUserDefaults standardUserDefaults] removeObjectForKey:kRefreshTokenKey];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:kClientIDKey];
    [[NSUserDefaults standardUserDefaults] synchronize];

    [GLOAuthBridge clearGoogleCookies];
}

#pragma mark - Internal Pipeline

- (void)mintCookiesAndBootstrapWithToken:(NSString *)accessToken
                              completion:(GLAuthCompletion)completion {
    self.state = GLAuthStateMintingCookies;

    [GLOAuthBridge mintCookiesWithAccessToken:accessToken completion:^(BOOL success, NSError *error) {
        if (!success) {
            self.state = GLAuthStateFailed;
            self.lastError = error;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) completion(NO, error);
            });
            return;
        }

        [self bootstrapSessionWithCompletion:completion];
    }];
}

- (void)refreshAndBootstrapWithCompletion:(GLAuthCompletion)completion {
    self.state = GLAuthStateMintingCookies;

    [GLOAuthBridge refreshTokenAndMintCookies:self.cachedRefreshToken
                                    clientID:self.cachedClientID
                                  completion:^(BOOL success, NSError *error) {
        if (!success) {
            // Fall back to re-extracting from keychain
            NSString *freshToken = [GLKeychainExtractor extractAccessToken];
            if (freshToken) {
                [self mintCookiesAndBootstrapWithToken:freshToken completion:completion];
            } else {
                self.state = GLAuthStateFailed;
                self.lastError = error;
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (completion) completion(NO, error);
                });
            }
            return;
        }

        [self bootstrapSessionWithCompletion:completion];
    }];
}

- (void)bootstrapSessionWithCompletion:(GLAuthCompletion)completion {
    self.state = GLAuthStateBootstrappingSession;

    GLGeminiSession *session = [[GLGeminiSession alloc] init];
    [session bootstrapWithCompletion:^(BOOL success, NSError *error) {
        if (success) {
            self.geminiSession = session;
            self.state = GLAuthStateAuthenticated;
            NSLog(@"[GLAuthManager] ✓ Fully authenticated. SNlM0e ready.");
        } else {
            self.state = GLAuthStateFailed;
            self.lastError = error;
            NSLog(@"[GLAuthManager] ✗ Session bootstrap failed: %@", error.localizedDescription);
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(success, error);
        });
    }];
}

@end
