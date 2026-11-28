#import "GLConversation.h"
#import "GLMessage.h"

@implementation GLConversation

+ (instancetype)newConversation {
    GLConversation *conv = [[GLConversation alloc] init];
    conv.conversationID = @"";
    conv.messages = [NSMutableArray array];
    conv.createdAt = [NSDate date];
    return conv;
}

- (void)updateWithConversationID:(NSString *)convID
                      responseID:(NSString *)respID
                        choiceID:(NSString *)choiceID {
    if (convID) self.conversationID = convID;
    if (respID) self.lastResponseID = respID;
    if (choiceID) self.lastChoiceID = choiceID;
}

@end
