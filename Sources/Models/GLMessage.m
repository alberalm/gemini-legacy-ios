#import "GLMessage.h"

@implementation GLMessage

+ (instancetype)userMessageWithText:(NSString *)text {
    return [self userMessageWithText:text attachmentRefs:nil];
}

+ (instancetype)userMessageWithText:(NSString *)text attachmentRefs:(NSArray<NSString *> *)refs {
    GLMessage *msg = [[GLMessage alloc] init];
    msg.text = text;
    msg.role = GLMessageRoleUser;
    msg.timestamp = [NSDate date];
    msg.attachmentRefs = refs;
    return msg;
}

+ (instancetype)modelMessageWithText:(NSString *)text choiceID:(NSString *)choiceID {
    GLMessage *msg = [[GLMessage alloc] init];
    msg.text = text;
    msg.role = GLMessageRoleModel;
    msg.timestamp = [NSDate date];
    msg.choiceID = choiceID;
    return msg;
}

@end
