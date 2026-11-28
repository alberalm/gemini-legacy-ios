#import "GLKeychainExtractor.h"
#import <Security/Security.h>

static NSString *const kGoogleSSOGroup = @"EQHXZ8M8AV.com.google.common.SSO";

// Known Google iOS OAuth client IDs (YouTube iOS, Google Drive iOS)
// These are public client IDs embedded in the app binaries.
static NSString *const kYouTubeClientID    = @"755541669657-sv0bs09oo02lp0bssfdaqfg0ntq0d7qo.apps.googleusercontent.com";
static NSString *const kGoogleDriveClientID = @"313892590415-qp0qit30bkqshlehoio7l1qpg6fmj20c.apps.googleusercontent.com";

@implementation GLKeychainExtractor

#pragma mark - Public Methods

+ (NSArray<NSDictionary *> *)extractSSOTokens {
    NSDictionary *query = @{
        (__bridge id)kSecClass:            (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrAccessGroup:  kGoogleSSOGroup,
        (__bridge id)kSecMatchLimit:       (__bridge id)kSecMatchLimitAll,
        (__bridge id)kSecReturnAttributes: @YES,
        (__bridge id)kSecReturnData:       @YES,
    };

    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);

    if (status != errSecSuccess) {
        NSLog(@"[GLKeychainExtractor] SecItemCopyMatching failed: %d", (int)status);
        return @[];
    }

    NSArray *items = (__bridge_transfer NSArray *)result;
    NSMutableArray<NSDictionary *> *tokens = [NSMutableArray array];

    for (NSDictionary *item in items) {
        NSMutableDictionary *entry = [NSMutableDictionary dictionary];

        NSString *account = item[(__bridge id)kSecAttrAccount];
        NSString *service = item[(__bridge id)kSecAttrService];
        NSData   *data    = item[(__bridge id)kSecValueData];

        if (account) entry[@"account"] = account;
        if (service) entry[@"service"] = service;

        if (data) {
            // Try to decode as UTF-8 string first (tokens are usually plain strings)
            NSString *tokenString = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            if (tokenString) {
                entry[@"token"] = tokenString;
            }

            // Also try as JSON (some entries store structured data)
            NSError *jsonError = nil;
            id jsonObj = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError];
            if (jsonObj && !jsonError) {
                entry[@"json"] = jsonObj;
            }
        }

        [tokens addObject:entry];
    }

    return tokens;
}

+ (NSString *)extractAccessToken {
    NSArray<NSDictionary *> *tokens = [self extractSSOTokens];

    // Look for access token entries — Google stores them under known service names
    NSArray *accessTokenKeys = @[
        @"com.google.sso.optional.1.accessToken",
        @"com.google.sso.optional.1.access_token",
        @"accessToken",
    ];

    for (NSDictionary *entry in tokens) {
        NSString *service = entry[@"service"];
        for (NSString *key in accessTokenKeys) {
            if ([service containsString:key] || [entry[@"account"] containsString:key]) {
                NSString *token = entry[@"token"];
                if (token.length > 0) {
                    NSLog(@"[GLKeychainExtractor] Found access token via service: %@", service);
                    return token;
                }
            }
        }

        // Check JSON payload for embedded tokens
        NSDictionary *json = entry[@"json"];
        if ([json isKindOfClass:[NSDictionary class]]) {
            for (NSString *key in accessTokenKeys) {
                NSString *val = json[key];
                if ([val isKindOfClass:[NSString class]] && val.length > 0) {
                    return val;
                }
            }
        }
    }

    // Fallback: return the first non-empty token that looks like an OAuth token
    for (NSDictionary *entry in tokens) {
        NSString *token = entry[@"token"];
        if (token.length > 40 && [token hasPrefix:@"ya29."]) {
            NSLog(@"[GLKeychainExtractor] Found OAuth access token by prefix match");
            return token;
        }
    }

    return nil;
}

+ (NSString *)extractRefreshToken {
    NSArray<NSDictionary *> *tokens = [self extractSSOTokens];

    NSArray *refreshTokenKeys = @[
        @"com.google.sso.optional.1.refreshToken",
        @"com.google.sso.optional.1.refresh_token",
        @"refreshToken",
        @"refresh_token",
    ];

    for (NSDictionary *entry in tokens) {
        NSString *service = entry[@"service"];
        for (NSString *key in refreshTokenKeys) {
            if ([service containsString:key] || [entry[@"account"] containsString:key]) {
                NSString *token = entry[@"token"];
                if (token.length > 0) {
                    return token;
                }
            }
        }

        NSDictionary *json = entry[@"json"];
        if ([json isKindOfClass:[NSDictionary class]]) {
            for (NSString *key in refreshTokenKeys) {
                NSString *val = json[key];
                if ([val isKindOfClass:[NSString class]] && val.length > 0) {
                    return val;
                }
            }
        }
    }

    // Fallback: token strings starting with "1//" are typically refresh tokens
    for (NSDictionary *entry in tokens) {
        NSString *token = entry[@"token"];
        if (token.length > 20 && [token hasPrefix:@"1//"]) {
            return token;
        }
    }

    return nil;
}

+ (NSString *)extractClientID {
    // Try to find client_id from keychain metadata
    NSArray<NSDictionary *> *tokens = [self extractSSOTokens];
    for (NSDictionary *entry in tokens) {
        NSDictionary *json = entry[@"json"];
        if ([json isKindOfClass:[NSDictionary class]]) {
            NSString *clientID = json[@"client_id"];
            if ([clientID isKindOfClass:[NSString class]] && clientID.length > 0) {
                return clientID;
            }
        }
    }

    // Check which Google app is installed and return its known client_id
    if ([[NSFileManager defaultManager] fileExistsAtPath:@"/Applications/YouTube.app"]) {
        return kYouTubeClientID;
    }
    if ([[NSFileManager defaultManager] fileExistsAtPath:@"/Applications/Google Drive.app"] ||
        [[NSFileManager defaultManager] fileExistsAtPath:@"/Applications/GoogleDrive.app"]) {
        return kGoogleDriveClientID;
    }

    // Default to YouTube's client ID
    return kYouTubeClientID;
}

+ (NSArray<NSDictionary *> *)dumpAllSSOKeychainItems {
    return [self extractSSOTokens];
}

@end
