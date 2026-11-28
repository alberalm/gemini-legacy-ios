#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, GLMessageRole) {
    GLMessageRoleUser,
    GLMessageRoleModel,
};

/**
 * GLMessage — a single message in a Gemini conversation.
 */
@interface GLMessage : NSObject

@property (nonatomic, copy)   NSString *text;
@property (nonatomic, assign) GLMessageRole role;
@property (nonatomic, strong) NSDate *timestamp;

/// References to uploaded files (the /contrib_service/ttl_1d/... paths returned by the upload endpoint).
@property (nonatomic, strong, nullable) NSArray<NSString *> *attachmentRefs;

/// The raw image data for user-attached images (kept for local display).
@property (nonatomic, strong, nullable) NSArray<NSData *> *attachmentImages;

/// For model responses: the choice_id Google assigned to this response.
@property (nonatomic, copy, nullable) NSString *choiceID;

+ (instancetype)userMessageWithText:(NSString *)text;
+ (instancetype)userMessageWithText:(NSString *)text attachmentRefs:(nullable NSArray<NSString *> *)refs;
+ (instancetype)modelMessageWithText:(NSString *)text choiceID:(nullable NSString *)choiceID;

@end
