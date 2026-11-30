#import "GLGeminiTransport.h"
#import "GLGeminiSession.h"
#import "Auth/GLAuthManager.h"
#import "Models/GLConversation.h"
#import "Models/GLMessage.h"

static NSString *const kStreamGenerateURL =
    @"https://gemini.google.com/_/BardChatUi/data/assistant.lamda.BardFrontendService/StreamGenerate";
static NSString *const kGeminiOrigin = @"https://gemini.google.com";

// ─── GLStreamResult ─────────────────────────────────────────────────────────

@implementation GLStreamResult
@end

// ─── GLGeminiTransport ──────────────────────────────────────────────────────

@interface GLGeminiTransport ()
@property (nonatomic, strong) NSURLSession *urlSession;
@end

@implementation GLGeminiTransport

- (instancetype)init {
    self = [super init];
    if (self) {
        _requestCounter = 100000;  // Starting value (mimics browser behavior)
        _maxAuthRetries = 1;

        NSURLSessionConfiguration *config = [NSURLSessionConfiguration defaultSessionConfiguration];
        config.HTTPCookieStorage = [NSHTTPCookieStorage sharedHTTPCookieStorage];
        config.HTTPShouldSetCookies = YES;
        config.HTTPCookieAcceptPolicy = NSHTTPCookieAcceptPolicyAlways;
        _urlSession = [NSURLSession sessionWithConfiguration:config];
    }
    return self;
}

#pragma mark - Public API

- (void)sendMessage:(NSString *)prompt
     inConversation:(GLConversation *)conversation
         completion:(GLTransportCompletion)completion {
    [self sendMessage:prompt withAttachments:nil inConversation:conversation completion:completion];
}

- (void)sendMessage:(NSString *)prompt
    withAttachments:(NSArray<NSString *> *)attachmentRefs
     inConversation:(GLConversation *)conversation
         completion:(GLTransportCompletion)completion {
    [self sendMessage:prompt
      withAttachments:attachmentRefs
       inConversation:conversation
         retriesLeft:self.maxAuthRetries
           completion:completion];
}

#pragma mark - Internal Send (with retry)

- (void)sendMessage:(NSString *)prompt
    withAttachments:(NSArray<NSString *> *)attachmentRefs
     inConversation:(GLConversation *)conversation
        retriesLeft:(NSInteger)retriesLeft
         completion:(GLTransportCompletion)completion {

    GLAuthManager *auth = [GLAuthManager sharedManager];
    GLGeminiSession *session = auth.geminiSession;

    // ── Pre-flight: ensure we have a valid session ──
    if (!session || !session.isValid) {
        NSLog(@"[GLGeminiTransport] No valid session. Attempting refresh...");
        [self refreshAndRetryMessage:prompt
                     withAttachments:attachmentRefs
                      inConversation:conversation
                         retriesLeft:retriesLeft
                          completion:completion];
        return;
    }

    // Proactive re-bootstrap if session is older than 15 minutes
    if (session.lastBootstrap &&
        [[NSDate date] timeIntervalSinceDate:session.lastBootstrap] > 15 * 60) {
        NSLog(@"[GLGeminiTransport] Session older than 15 min, proactive re-bootstrap...");
        [session bootstrapWithCompletion:^(BOOL success, NSError *error) {
            if (!success) {
                NSLog(@"[GLGeminiTransport] Proactive re-bootstrap failed, trying full refresh...");
                [self refreshAndRetryMessage:prompt
                             withAttachments:attachmentRefs
                              inConversation:conversation
                                 retriesLeft:retriesLeft
                                  completion:completion];
                return;
            }
            // Re-bootstrapped, now send
            [self doSendMessage:prompt
                withAttachments:attachmentRefs
                 inConversation:conversation
                    retriesLeft:retriesLeft
                     completion:completion];
        }];
        return;
    }

    [self doSendMessage:prompt
        withAttachments:attachmentRefs
         inConversation:conversation
            retriesLeft:retriesLeft
             completion:completion];
}

#pragma mark - Actual HTTP Request

- (void)doSendMessage:(NSString *)prompt
      withAttachments:(NSArray<NSString *> *)attachmentRefs
       inConversation:(GLConversation *)conversation
          retriesLeft:(NSInteger)retriesLeft
           completion:(GLTransportCompletion)completion {

    GLGeminiSession *session = [GLAuthManager sharedManager].geminiSession;

    // ── Build URL with query parameters ──
    NSURLComponents *urlComponents = [NSURLComponents componentsWithString:kStreamGenerateURL];
    NSMutableArray<NSURLQueryItem *> *queryItems = [NSMutableArray array];

    if (session.buildLabel) {
        [queryItems addObject:[NSURLQueryItem queryItemWithName:@"bl" value:session.buildLabel]];
    }
    [queryItems addObject:[NSURLQueryItem queryItemWithName:@"_reqid"
                                                     value:[@(self.requestCounter) stringValue]]];
    [queryItems addObject:[NSURLQueryItem queryItemWithName:@"rt" value:@"c"]];
    urlComponents.queryItems = queryItems;

    self.requestCounter += 100000;  // Increment like the browser does

    // ── Build f.req payload ──
    NSString *fReq = [self buildFReqWithPrompt:prompt
                                   attachments:attachmentRefs
                                conversationID:conversation.conversationID ?: @""
                                    responseID:conversation.lastResponseID ?: @""
                                      choiceID:conversation.lastChoiceID ?: @""];

    // ── Build POST body ──
    NSString *postBody = [NSString stringWithFormat:@"f.req=%@&at=%@",
                          [self urlEncode:fReq],
                          [self urlEncode:session.snlm0e]];

    // ── Build request ──
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:urlComponents.URL];
    request.HTTPMethod = @"POST";
    request.HTTPBody = [postBody dataUsingEncoding:NSUTF8StringEncoding];
    request.timeoutInterval = 60.0;

    [request setValue:@"application/x-www-form-urlencoded;charset=UTF-8"
   forHTTPHeaderField:@"Content-Type"];
    [request setValue:kGeminiOrigin forHTTPHeaderField:@"Origin"];
    [request setValue:kGeminiOrigin forHTTPHeaderField:@"Referer"];
    [request setValue:@"Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
                       "AppleWebKit/537.36 (KHTML, like Gecko) "
                       "Chrome/131.0.0.0 Safari/537.36"
   forHTTPHeaderField:@"User-Agent"];

    // SAPISIDHASH authorization
    NSString *sapisidHash = [session computeSAPISIDHash];
    if (sapisidHash) {
        [request setValue:sapisidHash forHTTPHeaderField:@"Authorization"];
    }

    // ── Fire ──
    NSLog(@"[GLGeminiTransport] Sending prompt (%lu chars) to StreamGenerate...",
          (unsigned long)prompt.length);

    NSURLSessionDataTask *task = [self.urlSession dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            if (error) {
                NSLog(@"[GLGeminiTransport] Network error: %@", error.localizedDescription);
                if (completion) completion(nil, error);
                return;
            }

            NSHTTPURLResponse *httpResp = (NSHTTPURLResponse *)response;
            NSLog(@"[GLGeminiTransport] HTTP %ld, %lu bytes",
                  (long)httpResp.statusCode, (unsigned long)data.length);

            // ── Auth failure detection ──
            if (httpResp.statusCode == 401 || httpResp.statusCode == 403) {
                if (retriesLeft > 0) {
                    NSLog(@"[GLGeminiTransport] Auth failure (HTTP %ld), refreshing...",
                          (long)httpResp.statusCode);
                    [self refreshAndRetryMessage:prompt
                                 withAttachments:attachmentRefs
                                  inConversation:conversation
                                     retriesLeft:retriesLeft - 1
                                      completion:completion];
                    return;
                }
                NSError *authErr = [self errorWithCode:401
                    message:@"Authentication failed after retry. Try signing out and back in."];
                if (completion) completion(nil, authErr);
                return;
            }

            if (httpResp.statusCode != 200) {
                NSString *body = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
                NSError *err = [self errorWithCode:httpResp.statusCode
                    message:[NSString stringWithFormat:@"HTTP %ld: %@",
                             (long)httpResp.statusCode,
                             [body substringToIndex:MIN(500, body.length)]]];
                if (completion) completion(nil, err);
                return;
            }

            // ── Parse response ──
            NSError *parseError = nil;
            GLStreamResult *result = [self parseStreamResponse:data error:&parseError];

            if (!result) {
                // Check if parse failure looks like an auth issue
                NSString *body = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
                BOOL looksLikeAuthIssue = [body containsString:@"accounts.google.com"]
                                       || [body containsString:@"ServiceLogin"]
                                       || data.length < 100;

                if (looksLikeAuthIssue && retriesLeft > 0) {
                    NSLog(@"[GLGeminiTransport] Response looks like auth redirect, refreshing...");
                    [self refreshAndRetryMessage:prompt
                                 withAttachments:attachmentRefs
                                  inConversation:conversation
                                     retriesLeft:retriesLeft - 1
                                      completion:completion];
                    return;
                }

                if (completion) completion(nil, parseError);
                return;
            }

            // ── Update conversation state ──
            [conversation updateWithConversationID:result.conversationID
                                        responseID:result.responseID
                                          choiceID:result.choiceID];

            // Add model message to conversation
            GLMessage *modelMsg = [GLMessage modelMessageWithText:result.text
                                                         choiceID:result.choiceID];
            [conversation.messages addObject:modelMsg];

            NSLog(@"[GLGeminiTransport] ✓ Got response (%lu chars)", (unsigned long)result.text.length);

            if (completion) completion(result, nil);
        }];
    [task resume];
}

#pragma mark - f.req Payload Builder

- (NSString *)buildFReqWithPrompt:(NSString *)prompt
                      attachments:(NSArray<NSString *> *)attachmentRefs
                   conversationID:(NSString *)convID
                       responseID:(NSString *)respID
                         choiceID:(NSString *)choiceID {
    /*
     * The f.req payload is a double-serialized JSON structure:
     *
     * Outer: [null, "<inner_json_string>"]
     *
     * Inner (when parsed): [
     *   [prompt, 0, null, [attachments], null, null, null],  // [0] prompt data
     *   null,                                                 // [1] reserved
     *   [conversation_id, response_id, choice_id],           // [2] context
     * ]
     *
     * Attachments (each): [[ref_path, 1], filename]
     */

    // Build the attachment array if present
    id attachmentArray = [NSNull null];
    if (attachmentRefs.count > 0) {
        NSMutableArray *atts = [NSMutableArray array];
        for (NSString *ref in attachmentRefs) {
            // Each attachment: [[ref_path, 1], "uploaded_file"]
            NSArray *att = @[@[ref, @1], @"uploaded_file"];
            [atts addObject:att];
        }
        attachmentArray = atts;
    }

    // Build inner structure
    NSArray *promptTuple = @[
        prompt,
        @0,
        [NSNull null],
        attachmentArray,
        [NSNull null],
        [NSNull null],
        [NSNull null],
    ];

    NSArray *contextTuple = @[convID, respID, choiceID];

    NSArray *innerStructure = @[promptTuple, [NSNull null], contextTuple];

    // Serialize inner to JSON string
    NSError *innerError = nil;
    NSData *innerData = [NSJSONSerialization dataWithJSONObject:innerStructure
                                                       options:0
                                                         error:&innerError];
    if (innerError) {
        NSLog(@"[GLGeminiTransport] Inner JSON serialization error: %@", innerError);
        return @"";
    }
    NSString *innerJSON = [[NSString alloc] initWithData:innerData encoding:NSUTF8StringEncoding];

    // Wrap in outer array: [null, "<inner_json>"]
    NSArray *outerStructure = @[[NSNull null], innerJSON];

    NSError *outerError = nil;
    NSData *outerData = [NSJSONSerialization dataWithJSONObject:outerStructure
                                                       options:0
                                                         error:&outerError];
    if (outerError) {
        NSLog(@"[GLGeminiTransport] Outer JSON serialization error: %@", outerError);
        return @"";
    }

    return [[NSString alloc] initWithData:outerData encoding:NSUTF8StringEncoding];
}

#pragma mark - Response Parser

static NSString *GLFindCandidateText(id obj) {
    if ([obj isKindOfClass:[NSString class]]) {
        NSString *str = (NSString *)obj;
        if (str.length == 0 ||
            [str hasPrefix:@"rc_"] ||
            [str hasPrefix:@"c_"] ||
            [str hasPrefix:@"r_"] ||
            [str hasPrefix:@"http://"] ||
            [str hasPrefix:@"https://"]) {
            return nil;
        }
        return str;
    }
    if ([obj isKindOfClass:[NSArray class]]) {
        NSString *longest = nil;
        for (id item in (NSArray *)obj) {
            NSString *cand = GLFindCandidateText(item);
            if (cand && (!longest || cand.length > longest.length)) {
                longest = cand;
            }
        }
        return longest;
    }
    return nil;
}

- (GLStreamResult *)parseStreamResponse:(NSData *)data error:(NSError **)outError {
    NSString *raw = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!raw) {
        if (outError) *outError = [self errorWithCode:10 message:@"Response is not valid UTF-8"];
        return nil;
    }

    NSString *body = raw;
    if ([body hasPrefix:@")]}\x27"]) {
        body = [body substringFromIndex:4];
    }

    NSArray<NSArray *> *chunks = [self extractJSONChunksFromBody:body];
    if (chunks.count == 0) {
        if (outError) *outError = [self errorWithCode:11 message:@"No JSON chunks found in response"];
        return nil;
    }

    BOOL foundAnyWrb = NO;
    NSString *bestText = nil;
    NSString *bestConvID = nil;
    NSString *bestRespID = nil;
    NSString *bestChoiceID = nil;
    NSArray *bestInner = nil;
    id lastCandidates = nil;

    NSArray *textPaths = @[
        @[@4, @0, @1, @0],
        @[@4, @0, @1, @0, @0],
        @[@4, @0, @2, @0],
        @[@4, @0, @0, @0],
    ];

    for (NSArray *chunk in chunks) {
        if (![chunk isKindOfClass:[NSArray class]]) continue;
        for (id item in chunk) {
            if (![item isKindOfClass:[NSArray class]]) continue;
            NSArray *row = (NSArray *)item;
            if (row.count < 2 ||
                ![row[0] isKindOfClass:[NSString class]] ||
                ![row[0] isEqualToString:@"wrb.fr"]) {
                continue;
            }

            foundAnyWrb = YES;

            NSString *innerJSONString = nil;
            if (row.count >= 3 && [row[2] isKindOfClass:[NSString class]]) {
                innerJSONString = row[2];
            } else if ([row[1] isKindOfClass:[NSString class]] &&
                       ([(NSString *)row[1] hasPrefix:@"["] || [(NSString *)row[1] hasPrefix:@"{"])) {
                innerJSONString = row[1];
            }

            if (!innerJSONString) continue;

            NSData *innerData = [innerJSONString dataUsingEncoding:NSUTF8StringEncoding];
            NSError *jsonError = nil;
            NSArray *inner = [NSJSONSerialization JSONObjectWithData:innerData options:0 error:&jsonError];
            if (jsonError || ![inner isKindOfClass:[NSArray class]]) continue;

            NSString *convID   = [self extractValueAtPath:@[@1, @0] fromArray:inner];
            NSString *respID   = [self extractValueAtPath:@[@1, @1] fromArray:inner];
            NSString *choiceID = [self extractValueAtPath:@[@4, @0, @0] fromArray:inner];
            if (convID.length > 0)   bestConvID = convID;
            if (respID.length > 0)   bestRespID = respID;
            if (choiceID.length > 0) bestChoiceID = choiceID;

            if (inner.count > 4 && [inner[4] isKindOfClass:[NSArray class]] && [(NSArray *)inner[4] count] > 0) {
                lastCandidates = inner[4];
                NSString *candidateText = nil;
                for (NSArray *path in textPaths) {
                    candidateText = [self extractValueAtPath:path fromArray:inner];
                    if (candidateText.length > 0) break;
                }
                if (!candidateText) {
                    candidateText = GLFindCandidateText([(NSArray *)inner[4] firstObject]);
                }
                if (candidateText.length > 0 && candidateText.length >= bestText.length) {
                    bestText = candidateText;
                    bestInner = inner;
                }
            }
        }
    }

    if (!foundAnyWrb) {
        if (outError) *outError = [self errorWithCode:12
            message:@"No \x27wrb.fr\x27 chunk found in response. The endpoint may have changed."];
        return nil;
    }

    if (bestText.length == 0) {
        NSLog(@"[GLGeminiTransport] Candidates payload: %@", lastCandidates);
        if (outError) *outError = [self errorWithCode:15
            message:@"Could not extract response text from candidate payload"];
        return nil;
    }

    GLStreamResult *result = [[GLStreamResult alloc] init];
    result.text = bestText;
    result.conversationID = bestConvID;
    result.responseID = bestRespID;
    result.choiceID = bestChoiceID;
    result.rawParsed = bestInner;
    return result;
}

#pragma mark - Chunk Extractor

- (NSArray<NSArray *> *)extractJSONChunksFromBody:(NSString *)body {
    NSMutableArray<NSArray *> *chunks = [NSMutableArray array];
    NSArray<NSString *> *lines = [body componentsSeparatedByString:@"\n"];

    NSMutableString *currentChunk = nil;
    NSUInteger expectedBytes = 0;
    NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];

    for (NSString *rawLine in lines) {
        NSString *line = [rawLine stringByTrimmingCharactersInSet:
                          [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (line.length == 0) continue;

        // Byte-count delimiter line
        if (!currentChunk &&
            [line rangeOfCharacterFromSet:nonDigits].location == NSNotFound &&
            line.length < 10) {
            expectedBytes = (NSUInteger)[line integerValue];
            continue;
        }

        // Fast path: single-line JSON array frame
        if (!currentChunk && [line hasPrefix:@"["]) {
            NSData *jsonData = [line dataUsingEncoding:NSUTF8StringEncoding];
            id parsed = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:nil];
            if ([parsed isKindOfClass:[NSArray class]]) {
                [chunks addObject:parsed];
                expectedBytes = 0;
                continue;
            }
        }

        // Multi-line JSON fallback using UTF-8 byte length
        if (!currentChunk) {
            currentChunk = [NSMutableString string];
        }
        [currentChunk appendString:rawLine];
        [currentChunk appendString:@"\n"];

        NSData *jsonData = [currentChunk dataUsingEncoding:NSUTF8StringEncoding];
        id parsed = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:nil];
        if ([parsed isKindOfClass:[NSArray class]]) {
            [chunks addObject:parsed];
            currentChunk = nil;
            expectedBytes = 0;
        } else if (expectedBytes > 0 && jsonData.length >= expectedBytes) {
            currentChunk = nil;
            expectedBytes = 0;
        }
    }

    if (chunks.count == 0) {
        NSLog(@"[GLGeminiTransport] Raw response preview: %@",
              [body substringToIndex:MIN(600, body.length)]);
    }

    return chunks;
}

#pragma mark - JSON Path Traversal

- (NSString *)extractValueAtPath:(NSArray<NSNumber *> *)path fromArray:(NSArray *)root {
    id current = root;
    for (NSNumber *index in path) {
        if (![current isKindOfClass:[NSArray class]]) return nil;
        NSArray *arr = (NSArray *)current;
        NSInteger idx = index.integerValue;
        if (idx < 0 || idx >= (NSInteger)arr.count) return nil;
        current = arr[idx];
        if ([current isKindOfClass:[NSNull class]]) return nil;
    }
    if ([current isKindOfClass:[NSString class]]) {
        return (NSString *)current;
    }
    return nil;
}

- (NSString *)findLongestStringInArray:(id)obj minLength:(NSUInteger)minLen {
    if ([obj isKindOfClass:[NSString class]]) {
        return [(NSString *)obj length] >= minLen ? obj : nil;
    }
    if ([obj isKindOfClass:[NSArray class]]) {
        NSString *longest = nil;
        for (id item in (NSArray *)obj) {
            NSString *candidate = [self findLongestStringInArray:item minLength:minLen];
            if (candidate && (!longest || candidate.length > longest.length)) {
                longest = candidate;
            }
        }
        return longest;
    }
    return nil;
}

#pragma mark - Auth Refresh + Retry

- (void)refreshAndRetryMessage:(NSString *)prompt
               withAttachments:(NSArray<NSString *> *)attachmentRefs
                inConversation:(GLConversation *)conversation
                   retriesLeft:(NSInteger)retriesLeft
                    completion:(GLTransportCompletion)completion {

    GLAuthManager *auth = [GLAuthManager sharedManager];

    [auth refreshAuthWithCompletion:^(BOOL success, NSError *error) {
        if (!success) {
            NSLog(@"[GLGeminiTransport] Auth refresh failed: %@", error.localizedDescription);
            NSError *err = [self errorWithCode:50
                message:[NSString stringWithFormat:
                    @"Authentication refresh failed: %@. Try signing out and back in.",
                    error.localizedDescription]];
            if (completion) completion(nil, err);
            return;
        }

        NSLog(@"[GLGeminiTransport] Auth refreshed successfully, retrying request...");
        [self sendMessage:prompt
          withAttachments:attachmentRefs
           inConversation:conversation
              retriesLeft:retriesLeft - 1
               completion:completion];
    }];
}

#pragma mark - Helpers

- (NSString *)urlEncode:(NSString *)string {
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    return [string stringByAddingPercentEncodingWithAllowedCharacters:allowed];
}

- (NSError *)errorWithCode:(NSInteger)code message:(NSString *)message {
    return [NSError errorWithDomain:@"GLGeminiTransport" code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

@end
