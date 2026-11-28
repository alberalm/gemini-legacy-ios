#import <Foundation/Foundation.h>

@class GLMessage;

/**
 * GLConversation — tracks a multi-turn Gemini conversation.
 *
 * Holds the conversation_id, response_id, and choice_id that Google assigns,
 * which must be echoed back in every subsequent StreamGenerate request to
 * continue the same thread.
 */
@interface GLConversation : NSObject

/// Google-assigned conversation ID (empty string for a brand-new chat).
@property (nonatomic, copy) NSString *conversationID;

/// The response_id from the most recent model response.
@property (nonatomic, copy, nullable) NSString *lastResponseID;

/// The choice_id from the most recent model response.
@property (nonatomic, copy, nullable) NSString *lastChoiceID;

/// Local display title (first user message, truncated).
@property (nonatomic, copy, nullable) NSString *title;

/// All messages in order.
@property (nonatomic, strong) NSMutableArray<GLMessage *> *messages;

/// Creation timestamp.
@property (nonatomic, strong) NSDate *createdAt;

/// Start a brand-new conversation.
+ (instancetype)newConversation;

/// Update tracking IDs from a parsed StreamGenerate response.
- (void)updateWithConversationID:(NSString *)convID
                      responseID:(NSString *)respID
                        choiceID:(NSString *)choiceID;

@end
