#import "GLKeychainExtractor.h"
#import <Security/Security.h>

static NSString *const kGoogleSSOGroup = @"EQHXZ8M8AV.com.google.common.SSO";

// Known Google iOS OAuth client IDs (YouTube iOS, Google Drive iOS)
// These are public client IDs embedded in the app binaries.
static NSString *const kYouTubeClientID    = @"755541669657-37sfm7r2irqekb2vctl1a6bpurkhcluh.apps.googleusercontent.com";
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
            NSString *tokenString = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            if (tokenString) {
                entry[@"token"] = tokenString;
            }

            NSError *jsonError = nil;
            id jsonObj = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError];
            if (jsonObj && !jsonError) {
                entry[@"json"] = jsonObj;
            }

            if (!entry[@"token"]) {
                id plistObj = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:nil];
                if ([plistObj isKindOfClass:[NSString class]] && [plistObj length] > 0) {
                    entry[@"token"] = plistObj;
                } else if ([plistObj isKindOfClass:[NSDictionary class]] && !entry[@"json"]) {
                    entry[@"json"] = plistObj;
                }
            }

            if (!entry[@"token"]) {
                NSString *latin1 = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
                if (latin1) {
                    NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:@"ya29\\.[A-Za-z0-9._-]+" options:0 error:nil];
                    NSTextCheckingResult *match = [regex firstMatchInString:latin1 options:0 range:NSMakeRange(0, latin1.length)];
                    if (match && match.range.location != NSNotFound) {
                        entry[@"token"] = [latin1 substringWithRange:match.range];
                    }
                }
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

    NSMutableDictionary<NSString *, NSString *> *lastUsedByAccount = [NSMutableDictionary dictionary];
    for (NSDictionary *entry in tokens) {
        NSString *service = entry[@"service"];
        NSString *account = entry[@"account"];
        NSString *token   = entry[@"token"];
        if ([service isEqualToString:@"com.google.sso.optional.1.lastUsed"] && account.length > 0 && token.length > 0) {
            lastUsedByAccount[account] = token;
        }
    }

    NSArray<NSDictionary *> *sortedTokens = [tokens sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        NSString *dateA = lastUsedByAccount[a[@"account"] ?: @""] ?: @"";
        NSString *dateB = lastUsedByAccount[b[@"account"] ?: @""] ?: @"";
        return [dateB compare:dateA];
    }];

    NSArray *refreshTokenKeys = @[
        @"com.google.sso.optional.1.refreshToken",
        @"com.google.sso.optional.1.refresh_token",
        @"refreshToken",
        @"refresh_token",
    ];

    for (NSDictionary *entry in sortedTokens) {
        NSString *service = entry[@"service"];
        NSString *token   = entry[@"token"];

        if ([token isKindOfClass:[NSString class]] && token.length > 0) {
            for (NSString *pair in [token componentsSeparatedByString:@"&"]) {
                NSRange eq = [pair rangeOfString:@"="];
                if (eq.location != NSNotFound) {
                    NSString *k = [pair substringToIndex:eq.location];
                    if ([k isEqualToString:@"refreshToken"] || [k isEqualToString:@"refresh_token"]) {
                        NSString *rawVal = [pair substringFromIndex:eq.location + 1];
                        NSString *decoded = [rawVal stringByRemovingPercentEncoding] ?: rawVal;
                        if (decoded.length > 0) {
                            NSLog(@"[GLKeychainExtractor] Extracted refresh token for account: %@", entry[@"account"]);
                            return decoded;
                        }
                    }
                }
            }
        }

        for (NSString *key in refreshTokenKeys) {
            if ([service containsString:key] || [entry[@"account"] containsString:key]) {
                if (token.length > 0 && ![token containsString:@"="]) {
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

    for (NSDictionary *entry in sortedTokens) {
        NSString *token = entry[@"token"];
        if (token.length > 20 && [token hasPrefix:@"1//"]) {
            return token;
        }
    }

    return nil;
}

+ (NSString *)extractClientID {
    return @"1020235863622-2mavq6gqv39c36gf5fvo01bh48gqibns.apps.googleusercontent.com";
}

+ (NSArray<NSDictionary *> *)dumpAllSSOKeychainItems {
    return [self extractSSOTokens];
}

@end
