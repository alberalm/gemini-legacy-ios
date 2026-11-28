#import "GLOAuthBridge.h"

static NSString *const kOAuthLoginURL   = @"https://accounts.google.com/OAuthLogin";
static NSString *const kMergeSessionURL = @"https://accounts.google.com/MergeSession";
static NSString *const kTokenRefreshURL = @"https://oauth2.googleapis.com/token";
static NSString *const kGeminiContinue  = @"https://gemini.google.com/app";

@implementation GLOAuthBridge

#pragma mark - Public API

+ (void)mintCookiesWithAccessToken:(NSString *)accessToken
                        completion:(GLOAuthBridgeCompletion)completion {
    if (!accessToken || accessToken.length == 0) {
        NSError *err = [NSError errorWithDomain:@"GLOAuthBridge"
                                           code:1
                                       userInfo:@{NSLocalizedDescriptionKey: @"Empty access token"}];
        if (completion) completion(NO, err);
        return;
    }

    [self step1_fetchUberAuthWithAccessToken:accessToken completion:^(NSString *uberAuth, NSError *error) {
        if (!uberAuth) {
            NSLog(@"[GLOAuthBridge] Step 1 failed: %@", error.localizedDescription);
            if (completion) completion(NO, error);
            return;
        }

        NSLog(@"[GLOAuthBridge] Got uberauth (%lu chars)", (unsigned long)uberAuth.length);

        [self step2_mergeSessionWithUberAuth:uberAuth completion:^(BOOL success, NSError *mergeError) {
            if (!success) {
                NSLog(@"[GLOAuthBridge] Step 2 failed: %@", mergeError.localizedDescription);
                if (completion) completion(NO, mergeError);
                return;
            }

            // Verify cookies landed
            BOOL hasCookies = [self hasValidGeminiCookies];
            NSLog(@"[GLOAuthBridge] MergeSession complete. Cookies valid: %@", hasCookies ? @"YES" : @"NO");

            if (!hasCookies) {
                NSError *cookieErr = [NSError errorWithDomain:@"GLOAuthBridge"
                                                        code:3
                                                    userInfo:@{NSLocalizedDescriptionKey:
                    @"MergeSession completed but expected cookies not found"}];
                if (completion) completion(NO, cookieErr);
                return;
            }

            if (completion) completion(YES, nil);
        }];
    }];
}

+ (void)refreshTokenAndMintCookies:(NSString *)refreshToken
                          clientID:(NSString *)clientID
                        completion:(GLOAuthBridgeCompletion)completion {
    [self refreshAccessTokenWithRefreshToken:refreshToken
                                   clientID:clientID
                                 completion:^(NSString *newAccessToken, NSError *error) {
        if (!newAccessToken) {
            if (completion) completion(NO, error);
            return;
        }

        [self mintCookiesWithAccessToken:newAccessToken completion:completion];
    }];
}

+ (BOOL)hasValidGeminiCookies {
    NSString *psid = [self cookieValueForName:@"__Secure-1PSID"];
    NSString *sapisid = [self cookieValueForName:@"SAPISID"];
    return (psid.length > 0 && sapisid.length > 0);
}

+ (NSString *)cookieValueForName:(NSString *)name {
    NSHTTPCookieStorage *jar = [NSHTTPCookieStorage sharedHTTPCookieStorage];
    for (NSHTTPCookie *cookie in jar.cookies) {
        if ([cookie.name isEqualToString:name] &&
            [cookie.domain hasSuffix:@".google.com"]) {
            return cookie.value;
        }
    }
    return nil;
}

+ (void)clearGoogleCookies {
    NSHTTPCookieStorage *jar = [NSHTTPCookieStorage sharedHTTPCookieStorage];
    for (NSHTTPCookie *cookie in [jar.cookies copy]) {
        if ([cookie.domain hasSuffix:@".google.com"]) {
            [jar deleteCookie:cookie];
        }
    }
}

#pragma mark - Step 1: OAuthLogin → uberauth

+ (void)step1_fetchUberAuthWithAccessToken:(NSString *)accessToken
                                completion:(void(^)(NSString *, NSError *))completion {
    // Build URL: /OAuthLogin?issueuberauth=1
    NSURLComponents *components = [NSURLComponents componentsWithString:kOAuthLoginURL];
    components.queryItems = @[
        [NSURLQueryItem queryItemWithName:@"issueuberauth" value:@"1"],
    ];

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:components.URL];
    request.HTTPMethod = @"GET";
    [request setValue:[NSString stringWithFormat:@"Bearer %@", accessToken]
   forHTTPHeaderField:@"Authorization"];
    [request setValue:@"Mozilla/5.0 (iPad; CPU OS 10_3_3 like Mac OS X) GeminiLegacy/0.1"
   forHTTPHeaderField:@"User-Agent"];

    // Important: do NOT follow redirects for this step — we want the raw response body
    NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config
                                                          delegate:nil
                                                     delegateQueue:nil];

    NSURLSessionDataTask *task = [session dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            if (error) {
                completion(nil, error);
                return;
            }

            NSHTTPURLResponse *httpResp = (NSHTTPURLResponse *)response;
            NSString *body = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];

            if (httpResp.statusCode != 200 || body.length == 0) {
                NSError *err = [NSError errorWithDomain:@"GLOAuthBridge"
                                                   code:2
                                               userInfo:@{
                    NSLocalizedDescriptionKey:
                        [NSString stringWithFormat:@"OAuthLogin returned HTTP %ld: %@",
                         (long)httpResp.statusCode, body ?: @"(empty)"]
                }];
                completion(nil, err);
                return;
            }

            // The response body is the raw uberauth token string
            NSString *uberAuth = [body stringByTrimmingCharactersInSet:
                                  [NSCharacterSet whitespaceAndNewlineCharacterSet]];
            completion(uberAuth, nil);
        }];
    [task resume];
}

#pragma mark - Step 2: MergeSession → cookies

+ (void)step2_mergeSessionWithUberAuth:(NSString *)uberAuth
                            completion:(void(^)(BOOL, NSError *))completion {
    // Build URL: /MergeSession?service=gaia&continue=...&uberauth=...
    NSURLComponents *components = [NSURLComponents componentsWithString:kMergeSessionURL];
    components.queryItems = @[
        [NSURLQueryItem queryItemWithName:@"service"   value:@"gaia"],
        [NSURLQueryItem queryItemWithName:@"continue"  value:kGeminiContinue],
        [NSURLQueryItem queryItemWithName:@"uberauth"  value:uberAuth],
    ];

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:components.URL];
    request.HTTPMethod = @"GET";
    [request setValue:@"Mozilla/5.0 (iPad; CPU OS 10_3_3 like Mac OS X) GeminiLegacy/0.1"
   forHTTPHeaderField:@"User-Agent"];

    // Use the shared cookie storage so Set-Cookie headers are persisted
    NSURLSessionConfiguration *config = [NSURLSessionConfiguration defaultSessionConfiguration];
    config.HTTPCookieAcceptPolicy = NSHTTPCookieAcceptPolicyAlways;
    config.HTTPCookieStorage = [NSHTTPCookieStorage sharedHTTPCookieStorage];
    config.HTTPShouldSetCookies = YES;

    NSURLSession *session = [NSURLSession sessionWithConfiguration:config
                                                          delegate:nil
                                                     delegateQueue:nil];

    NSURLSessionDataTask *task = [session dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            if (error) {
                completion(NO, error);
                return;
            }

            NSHTTPURLResponse *httpResp = (NSHTTPURLResponse *)response;
            NSLog(@"[GLOAuthBridge] MergeSession HTTP %ld", (long)httpResp.statusCode);

            // Even 302 redirects are OK — the cookies are set during the redirect chain
            completion(YES, nil);
        }];
    [task resume];
}

#pragma mark - Token Refresh

+ (void)refreshAccessTokenWithRefreshToken:(NSString *)refreshToken
                                  clientID:(NSString *)clientID
                                completion:(void(^)(NSString *, NSError *))completion {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:
                                    [NSURL URLWithString:kTokenRefreshURL]];
    request.HTTPMethod = @"POST";
    [request setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];

    NSString *body = [NSString stringWithFormat:
        @"grant_type=refresh_token&refresh_token=%@&client_id=%@",
        [self urlEncode:refreshToken],
        [self urlEncode:clientID]];
    request.HTTPBody = [body dataUsingEncoding:NSUTF8StringEncoding];

    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            if (error) {
                completion(nil, error);
                return;
            }

            NSError *jsonError = nil;
            NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError];
            if (jsonError || !json[@"access_token"]) {
                NSString *body = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
                NSError *err = [NSError errorWithDomain:@"GLOAuthBridge" code:4
                    userInfo:@{NSLocalizedDescriptionKey:
                        [NSString stringWithFormat:@"Token refresh failed: %@", body]}];
                completion(nil, err);
                return;
            }

            completion(json[@"access_token"], nil);
        }];
    [task resume];
}

#pragma mark - Helpers

+ (NSString *)urlEncode:(NSString *)string {
    return [string stringByAddingPercentEncodingWithAllowedCharacters:
            [NSCharacterSet URLQueryAllowedCharacterSet]];
}

@end
