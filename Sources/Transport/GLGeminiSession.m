#import "GLGeminiSession.h"
#import <CommonCrypto/CommonDigest.h>

static NSString *const kGeminiAppURL = @"https://gemini.google.com/app";
static NSString *const kGeminiOrigin = @"https://gemini.google.com";

@interface GLGeminiSession ()
@property (nonatomic, readwrite) NSString *snlm0e;
@property (nonatomic, readwrite) NSString *buildLabel;
@property (nonatomic, readwrite) NSDate *lastBootstrap;
@end

@implementation GLGeminiSession

- (BOOL)isValid {
    return self.snlm0e.length > 0;
}

#pragma mark - Bootstrap

- (void)bootstrapWithCompletion:(void(^)(BOOL, NSError *))completion {
    NSURL *url = [NSURL URLWithString:kGeminiAppURL];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"GET";
    [request setValue:@"Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
                       "AppleWebKit/537.36 (KHTML, like Gecko) "
                       "Chrome/131.0.0.0 Safari/537.36"
   forHTTPHeaderField:@"User-Agent"];
    [request setValue:@"text/html,application/xhtml+xml" forHTTPHeaderField:@"Accept"];

    // Use the shared cookie storage (where OAuthBridge put the cookies)
    NSURLSessionConfiguration *config = [NSURLSessionConfiguration defaultSessionConfiguration];
    config.HTTPCookieStorage = [NSHTTPCookieStorage sharedHTTPCookieStorage];
    config.HTTPShouldSetCookies = YES;
    config.HTTPCookieAcceptPolicy = NSHTTPCookieAcceptPolicyAlways;

    NSURLSession *session = [NSURLSession sessionWithConfiguration:config];

    NSURLSessionDataTask *task = [session dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            if (error) {
                NSLog(@"[GLGeminiSession] Bootstrap network error: %@", error);
                if (completion) completion(NO, error);
                return;
            }

            NSHTTPURLResponse *httpResp = (NSHTTPURLResponse *)response;
            NSLog(@"[GLGeminiSession] Bootstrap HTTP %ld (%@), %lu bytes",
                  (long)httpResp.statusCode, httpResp.URL.absoluteString, (unsigned long)data.length);

            if (httpResp.URL.host && ![httpResp.URL.host isEqualToString:@"gemini.google.com"]) {
                NSError *err = [self errorWithCode:4
                    message:[NSString stringWithFormat:
                        @"Redirected to %@ — cookies were rejected or incomplete (include __Secure-1PSIDCC).",
                        httpResp.URL.host]];
                if (completion) completion(NO, err);
                return;
            }

            if (httpResp.statusCode != 200) {
                NSError *err = [self errorWithCode:1
                    message:[NSString stringWithFormat:
                        @"gemini.google.com returned HTTP %ld (expected 200). "
                         "Cookies may be invalid or the page requires redirect.",
                        (long)httpResp.statusCode]];
                if (completion) completion(NO, err);
                return;
            }

            NSString *html = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            if (!html) {
                NSError *err = [self errorWithCode:2 message:@"Could not decode response as UTF-8"];
                if (completion) completion(NO, err);
                return;
            }

            // Extract SNlM0e
            NSString *snlm0e = [self extractRegex:@"\"SNlM0e\":\"([^\"]+)\"" fromHTML:html];
            if (!snlm0e) {
                // Check if we got a login page instead
                BOOL isLoginPage = [html containsString:@"accounts.google.com/signin"]
                                || [html containsString:@"accounts.google.com/ServiceLogin"];
                NSString *msg = isLoginPage
                    ? @"Google returned a login page — cookies did not authenticate. "
                       "Re-run the OAuthLogin+MergeSession flow."
                    : @"SNlM0e token not found in Gemini page HTML. "
                       "The page may have loaded in guest mode.";
                NSError *err = [self errorWithCode:3 message:msg];
                if (completion) completion(NO, err);
                return;
            }

            // Extract build label (bl parameter)
            NSString *bl = [self extractRegex:@"\"cfb2h\":\"([^\"]+)\"" fromHTML:html];
            if (!bl) {
                // Try alternative pattern
                bl = [self extractRegex:@"boq_assistant-bard-web-server[^\"]*" fromHTML:html];
            }

            self.snlm0e = snlm0e;
            self.buildLabel = bl;
            self.lastBootstrap = [NSDate date];

            NSLog(@"[GLGeminiSession] ✓ Bootstrap success!");
            NSLog(@"[GLGeminiSession]   SNlM0e: %@...(%lu chars)",
                  [snlm0e substringToIndex:MIN(20, snlm0e.length)],
                  (unsigned long)snlm0e.length);
            if (bl) {
                NSLog(@"[GLGeminiSession]   Build label: %@", bl);
            }

            if (completion) completion(YES, nil);
        }];
    [task resume];
}

#pragma mark - SAPISIDHASH

- (NSString *)computeSAPISIDHash {
    // Read SAPISID cookie
    NSHTTPCookieStorage *jar = [NSHTTPCookieStorage sharedHTTPCookieStorage];
    NSString *sapisid = nil;
    for (NSHTTPCookie *cookie in jar.cookies) {
        if ([cookie.name isEqualToString:@"SAPISID"] &&
            [cookie.domain hasSuffix:@".google.com"]) {
            sapisid = cookie.value;
            break;
        }
    }

    if (!sapisid) {
        // Also try __Secure-3PAPISID
        for (NSHTTPCookie *cookie in jar.cookies) {
            if ([cookie.name isEqualToString:@"__Secure-3PAPISID"] &&
                [cookie.domain hasSuffix:@".google.com"]) {
                sapisid = cookie.value;
                break;
            }
        }
    }

    if (!sapisid) {
        NSLog(@"[GLGeminiSession] No SAPISID cookie found for SAPISIDHASH computation");
        return nil;
    }

    // SAPISIDHASH = <timestamp>_<SHA1(timestamp + " " + SAPISID + " " + origin)>
    long long timestamp = (long long)[[NSDate date] timeIntervalSince1970];
    NSString *input = [NSString stringWithFormat:@"%lld %@ %@", timestamp, sapisid, kGeminiOrigin];

    // SHA-1 hash
    NSData *inputData = [input dataUsingEncoding:NSUTF8StringEncoding];
    uint8_t digest[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(inputData.bytes, (CC_LONG)inputData.length, digest);

    NSMutableString *hexHash = [NSMutableString stringWithCapacity:CC_SHA1_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_SHA1_DIGEST_LENGTH; i++) {
        [hexHash appendFormat:@"%02x", digest[i]];
    }

    return [NSString stringWithFormat:@"SAPISIDHASH %lld_%@", timestamp, hexHash];
}

#pragma mark - Invalidate

- (void)invalidate {
    self.snlm0e = nil;
    self.buildLabel = nil;
    self.lastBootstrap = nil;
}

#pragma mark - Helpers

- (NSString *)extractRegex:(NSString *)pattern fromHTML:(NSString *)html {
    NSError *regexError = nil;
    NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:pattern
                                                                          options:0
                                                                            error:&regexError];
    if (regexError) {
        NSLog(@"[GLGeminiSession] Regex error: %@", regexError);
        return nil;
    }

    NSTextCheckingResult *match = [regex firstMatchInString:html
                                                   options:0
                                                     range:NSMakeRange(0, html.length)];
    if (!match || match.numberOfRanges < 2) {
        return nil;
    }

    return [html substringWithRange:[match rangeAtIndex:1]];
}

- (NSError *)errorWithCode:(NSInteger)code message:(NSString *)message {
    return [NSError errorWithDomain:@"GLGeminiSession" code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

@end
