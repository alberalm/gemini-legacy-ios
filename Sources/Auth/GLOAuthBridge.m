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

static NSString *const kSavedCookiesPlist = @"/var/mobile/Library/Preferences/com.gemini.legacy.cookies.plist";

+ (void)saveCookieDictionary:(NSDictionary<NSString *, NSString *> *)cookies {
    if (cookies.count == 0) return;
    NSMutableDictionary *merged = [NSMutableDictionary dictionaryWithContentsOfFile:kSavedCookiesPlist] ?: [NSMutableDictionary dictionary];
    [merged addEntriesFromDictionary:cookies];
    [merged writeToFile:kSavedCookiesPlist atomically:YES];
    [self loadSavedPlistCookies];
}

+ (void)saveManualCookiesWithPSID:(NSString *)psid psidts:(NSString *)psidts sapisid:(NSString *)sapisid {
    if (psid.length == 0 || sapisid.length == 0) return;
    NSMutableDictionary *dict = [NSMutableDictionary dictionaryWithDictionary:@{
        @"__Secure-1PSID": psid,
        @"SAPISID": sapisid,
    }];
    if (psidts.length > 0) dict[@"__Secure-1PSIDTS"] = psidts;
    [self saveCookieDictionary:dict];
}

+ (void)saveCookieHeaderString:(NSString *)cookieHeader {
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    for (NSString *part in [cookieHeader componentsSeparatedByString:@";"]) {
        NSString *trimmed = [part stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSRange eq = [trimmed rangeOfString:@"="];
        if (eq.location != NSNotFound && eq.location > 0) {
            NSString *name = [trimmed substringToIndex:eq.location];
            NSString *val  = [trimmed substringFromIndex:eq.location + 1];
            if (val.length > 0) dict[name] = val;
        }
    }
    [self saveCookieDictionary:dict];
}

+ (BOOL)loadSavedPlistCookies {
    NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:kSavedCookiesPlist];
    if (![dict isKindOfClass:[NSDictionary class]] || dict.count == 0) return NO;

    NSHTTPCookieStorage *jar = [NSHTTPCookieStorage sharedHTTPCookieStorage];
    NSDate *expires = [NSDate dateWithTimeIntervalSinceNow:30 * 86400];

    for (NSString *name in dict) {
        NSString *val = dict[name];
        if (![val isKindOfClass:[NSString class]] || val.length == 0) continue;
        NSDictionary *props = @{
            NSHTTPCookieDomain:  @".google.com",
            NSHTTPCookiePath:    @"/",
            NSHTTPCookieSecure:  @"TRUE",
            NSHTTPCookieExpires: expires,
            NSHTTPCookieName:    name,
            NSHTTPCookieValue:   val,
        };
        NSHTTPCookie *cookie = [NSHTTPCookie cookieWithProperties:props];
        if (cookie) [jar setCookie:cookie];
    }

    return [self hasValidGeminiCookies];
}

+ (BOOL)loadSystemGoogleCookies {
    if ([self loadSavedPlistCookies]) {
        return YES;
    }
    NSString *path = @"/var/mobile/Library/Cookies/Cookies.binarycookies";
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (data.length < 8) return NO;

    const uint8_t *bytes = (const uint8_t *)data.bytes;
    if (memcmp(bytes, "cook", 4) != 0) return NO;

    uint32_t numPagesBE = 0;
    memcpy(&numPagesBE, bytes + 4, 4);
    uint32_t numPages = CFSwapInt32BigToHost(numPagesBE);
    if (numPages == 0 || numPages > 1024 || 8 + (NSUInteger)numPages * 4 > data.length) return NO;

    NSHTTPCookieStorage *jar = [NSHTTPCookieStorage sharedHTTPCookieStorage];
    NSUInteger pageOffset = 8 + (NSUInteger)numPages * 4;

    for (uint32_t p = 0; p < numPages; p++) {
        uint32_t pageSizeBE = 0;
        memcpy(&pageSizeBE, bytes + 8 + p * 4, 4);
        uint32_t pageSize = CFSwapInt32BigToHost(pageSizeBE);
        if (pageSize < 16 || pageOffset + pageSize > data.length) break;

        uint32_t numCookiesLE = 0;
        memcpy(&numCookiesLE, bytes + pageOffset + 4, 4);
        uint32_t numCookies = CFSwapInt32LittleToHost(numCookiesLE);
        if (8 + (NSUInteger)numCookies * 4 > pageSize) {
            pageOffset += pageSize;
            continue;
        }

        for (uint32_t c = 0; c < numCookies; c++) {
            uint32_t cOffLE = 0;
            memcpy(&cOffLE, bytes + pageOffset + 8 + c * 4, 4);
            uint32_t cOff = CFSwapInt32LittleToHost(cOffLE);
            NSUInteger recStart = pageOffset + cOff;
            if (recStart + 56 > pageOffset + pageSize) continue;

            uint32_t recSizeLE = 0, flagsLE = 0, urlOffLE = 0, nameOffLE = 0, pathOffLE = 0, valOffLE = 0;
            uint64_t expBitsLE = 0;
            memcpy(&recSizeLE, bytes + recStart + 0, 4);
            memcpy(&flagsLE,   bytes + recStart + 8, 4);
            memcpy(&urlOffLE,  bytes + recStart + 16, 4);
            memcpy(&nameOffLE, bytes + recStart + 20, 4);
            memcpy(&pathOffLE, bytes + recStart + 24, 4);
            memcpy(&valOffLE,  bytes + recStart + 28, 4);
            memcpy(&expBitsLE, bytes + recStart + 40, 8);

            uint32_t recSize = CFSwapInt32LittleToHost(recSizeLE);
            uint32_t flags   = CFSwapInt32LittleToHost(flagsLE);
            uint32_t urlOff  = CFSwapInt32LittleToHost(urlOffLE);
            uint32_t nameOff = CFSwapInt32LittleToHost(nameOffLE);
            uint32_t pathOff = CFSwapInt32LittleToHost(pathOffLE);
            uint32_t valOff  = CFSwapInt32LittleToHost(valOffLE);
            uint64_t expBits = CFSwapInt64LittleToHost(expBitsLE);
            double expTime = 0;
            memcpy(&expTime, &expBits, 8);

            if (recSize < 56 || recStart + recSize > pageOffset + pageSize) continue;

            NSString *(^readStr)(uint32_t) = ^NSString *(uint32_t off) {
                if (off < 32 || off >= recSize) return nil;
                const char *ptr = (const char *)(bytes + recStart + off);
                size_t maxLen = recSize - off;
                size_t len = strnlen(ptr, maxLen);
                if (len == maxLen) return nil;
                return [[NSString alloc] initWithBytes:ptr length:len encoding:NSUTF8StringEncoding];
            };

            NSString *domain = readStr(urlOff);
            NSString *name   = readStr(nameOff);
            NSString *cpath  = readStr(pathOff);
            NSString *value  = readStr(valOff);

            if (domain.length > 0 && name.length > 0 && value != nil &&
                ([domain hasSuffix:@".google.com"] || [domain isEqualToString:@"google.com"])) {
                NSMutableDictionary *props = [NSMutableDictionary dictionaryWithDictionary:@{
                    NSHTTPCookieDomain: domain,
                    NSHTTPCookieName:   name,
                    NSHTTPCookiePath:   cpath.length > 0 ? cpath : @"/",
                    NSHTTPCookieValue:  value,
                }];
                if ((flags & 0x1) || [name hasPrefix:@"__Secure-"]) {
                    props[NSHTTPCookieSecure] = @"TRUE";
                }
                if (expTime > 0) {
                    props[NSHTTPCookieExpires] = [NSDate dateWithTimeIntervalSinceReferenceDate:expTime];
                }
                NSHTTPCookie *cookie = [NSHTTPCookie cookieWithProperties:props];
                if (cookie) {
                    [jar setCookie:cookie];
                    if ([name isEqualToString:@"__Secure-1PSID"] || [name isEqualToString:@"SAPISID"]) {
                        NSLog(@"[GLOAuthBridge] Loaded %@ (%lu chars, expires: %@)", name, (unsigned long)value.length, cookie.expiresDate);
                    }
                }
            }
        }
        pageOffset += pageSize;
    }

    return [self hasValidGeminiCookies];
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
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    return [string stringByAddingPercentEncodingWithAllowedCharacters:allowed];
}

@end
