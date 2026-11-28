#import <Foundation/Foundation.h>

@class GLConversation;
@class GLMessage;

/**
 * GLGeminiTransport
 *
 * Sends chat requests to Gemini's BardFrontendService/StreamGenerate endpoint
 * and parses the double-serialized JSON responses.
 *
 * Handles:
 *   - Building the f.req payload (double-serialized JSON envelope)
 *   - SAPISIDHASH authorization header on every request
 *   - Parsing chunked responses to extract text + conversation IDs
 *   - Multi-turn conversations (echoing conv/response/choice IDs)
 *   - Automatic cookie refresh + SNlM0e re-bootstrap on auth failure
 *   - File/image attachment references in prompts
 */

/// Result returned from a successful StreamGenerate call.
@interface GLStreamResult : NSObject
@property (nonatomic, copy) NSString *text;             // Model response text
@property (nonatomic, copy, nullable) NSString *conversationID;
@property (nonatomic, copy, nullable) NSString *responseID;
@property (nonatomic, copy, nullable) NSString *choiceID;
@property (nonatomic, strong, nullable) NSArray *rawParsed; // Full parsed inner array for debugging
@end

typedef void(^GLTransportCompletion)(GLStreamResult * _Nullable result, NSError * _Nullable error);

@interface GLGeminiTransport : NSObject

/// Auto-incrementing request ID for the _reqid parameter.
@property (nonatomic, assign) NSInteger requestCounter;

/// Maximum number of automatic auth-refresh retries per request (default: 1).
@property (nonatomic, assign) NSInteger maxAuthRetries;

/// Send a text prompt (new conversation or continuation).
/// If conversation.conversationID is empty, starts a new thread.
- (void)sendMessage:(NSString *)prompt
     inConversation:(GLConversation *)conversation
         completion:(GLTransportCompletion)completion;

/// Send a text prompt with file/image attachment references.
/// attachmentRefs are paths like /contrib_service/ttl_1d/... from GLFileUploader.
- (void)sendMessage:(NSString *)prompt
     withAttachments:(nullable NSArray<NSString *> *)attachmentRefs
     inConversation:(GLConversation *)conversation
         completion:(GLTransportCompletion)completion;

@end
