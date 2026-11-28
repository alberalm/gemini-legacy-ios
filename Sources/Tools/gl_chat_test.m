/**
 * gl_chat_test — Standalone CLI tool to test the Gemini chat transport.
 *
 * Run on a jailbroken iPad 4 via SSH:
 *
 *   ./gl_chat_test                        # Auth + single prompt
 *   ./gl_chat_test "What is 2+2?"         # Auth + specific prompt
 *   ./gl_chat_test --multi                 # Auth + interactive multi-turn session
 *   ./gl_chat_test --cookies "prompt"      # Skip auth, use existing cookies
 *
 * Requires gl_auth_test to have passed first (or existing valid cookies).
 *
 * Exit codes:
 *   0 = success
 *   1 = auth failed
 *   2 = transport/parse failed
 */

#import <Foundation/Foundation.h>
#import "Auth/GLAuthManager.h"
#import "Transport/GLGeminiSession.h"
#import "Transport/GLGeminiTransport.h"
#import "Models/GLConversation.h"
#import "Models/GLMessage.h"

// ─── Helpers ────────────────────────────────────────────────────────────────

static void printSep(NSString *title) {
    fprintf(stderr, "\n════════════════════════════════════════════════════════════\n");
    fprintf(stderr, "  %s\n", [title UTF8String]);
    fprintf(stderr, "════════════════════════════════════════════════════════════\n\n");
}

static void printOK(NSString *msg)   { fprintf(stderr, "  ✓ %s\n", [msg UTF8String]); }
static void printFail(NSString *msg) { fprintf(stderr, "  ✗ %s\n", [msg UTF8String]); }
static void printInfo(NSString *msg) { fprintf(stderr, "  · %s\n", [msg UTF8String]); }

// ─── Auth ───────────────────────────────────────────────────────────────────

static BOOL doAuth(void) {
    printSep(@"Authenticating");
    __block BOOL ok = NO;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);

    GLAuthManager *auth = [GLAuthManager sharedManager];
    [auth authenticateWithCompletion:^(BOOL success, NSError *error) {
        if (success) {
            printOK(@"Authenticated. SNlM0e ready.");
        } else {
            printFail([NSString stringWithFormat:@"Auth failed: %@", error.localizedDescription]);
        }
        ok = success;
        dispatch_semaphore_signal(sem);
    }];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC));
    return ok;
}

// ─── Send One Message ───────────────────────────────────────────────────────

static int sendOneMessage(NSString *prompt, GLConversation *conv, GLGeminiTransport *transport) {
    printInfo([NSString stringWithFormat:@"You: %@", prompt]);
    fprintf(stderr, "\n");

    // Add user message to conversation
    [conv.messages addObject:[GLMessage userMessageWithText:prompt]];

    __block int result = 0;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);

    [transport sendMessage:prompt inConversation:conv completion:^(GLStreamResult *res, NSError *error) {
        if (error) {
            printFail([NSString stringWithFormat:@"Error: %@", error.localizedDescription]);
            result = 2;
        } else {
            // Print the response
            fprintf(stdout, "%s\n", [res.text UTF8String]);

            fprintf(stderr, "\n");
            printOK([NSString stringWithFormat:@"Response: %lu chars", (unsigned long)res.text.length]);
            if (res.conversationID) {
                printInfo([NSString stringWithFormat:@"Conversation ID: %@", res.conversationID]);
            }
            if (res.responseID) {
                printInfo([NSString stringWithFormat:@"Response ID:     %@",
                           [res.responseID substringToIndex:MIN(40, res.responseID.length)]]);
            }
        }
        dispatch_semaphore_signal(sem);
    }];

    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_SEC));
    return result;
}

// ─── Interactive Multi-Turn ─────────────────────────────────────────────────

static int interactiveSession(GLGeminiTransport *transport) {
    printSep(@"Interactive Multi-Turn Chat");
    printInfo(@"Type your messages. Press Ctrl+D or type /quit to exit.");
    printInfo(@"Conversation state is tracked automatically.\n");

    GLConversation *conv = [GLConversation newConversation];
    char buf[4096];

    while (1) {
        fprintf(stderr, "  You> ");
        if (!fgets(buf, sizeof(buf), stdin)) break;  // EOF (Ctrl+D)

        NSString *input = [[NSString stringWithUTF8String:buf]
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];

        if (input.length == 0) continue;
        if ([input isEqualToString:@"/quit"] || [input isEqualToString:@"/exit"]) break;

        int rc = sendOneMessage(input, conv, transport);
        if (rc != 0) return rc;
        fprintf(stderr, "\n");
    }

    printInfo([NSString stringWithFormat:@"Session ended. %lu messages in conversation.",
               (unsigned long)conv.messages.count]);
    return 0;
}

// ─── Main ───────────────────────────────────────────────────────────────────

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        fprintf(stderr, "\n  Gemini Legacy — Chat Transport Test Tool v0.1\n");

        NSArray<NSString *> *args = [[NSProcessInfo processInfo] arguments];

        BOOL skipAuth = NO;
        BOOL multiTurn = NO;
        NSString *prompt = nil;

        for (NSUInteger i = 1; i < args.count; i++) {
            NSString *arg = args[i];
            if ([arg isEqualToString:@"--cookies"]) {
                skipAuth = YES;
            } else if ([arg isEqualToString:@"--multi"]) {
                multiTurn = YES;
            } else if ([arg isEqualToString:@"--help"] || [arg isEqualToString:@"-h"]) {
                fprintf(stderr, "\nUsage: gl_chat_test [OPTIONS] [PROMPT]\n\n");
                fprintf(stderr, "  (no prompt)        Default test prompt\n");
                fprintf(stderr, "  \"Your prompt\"      Single prompt, single response\n");
                fprintf(stderr, "  --multi            Interactive multi-turn session\n");
                fprintf(stderr, "  --cookies          Skip auth, use existing cookies\n");
                fprintf(stderr, "  --help             Show this help\n\n");
                return 0;
            } else if (![arg hasPrefix:@"--"]) {
                prompt = arg;
            }
        }

        // ── Auth ──
        if (skipAuth) {
            printInfo(@"Skipping auth, using existing cookies...");
            GLAuthManager *auth = [GLAuthManager sharedManager];
            if (!auth.geminiSession || !auth.geminiSession.isValid) {
                // Need at least an SNlM0e — do a bootstrap
                printInfo(@"Bootstrapping session from existing cookies...");
                __block BOOL ok = NO;
                dispatch_semaphore_t sem = dispatch_semaphore_create(0);
                GLGeminiSession *session = [[GLGeminiSession alloc] init];
                [session bootstrapWithCompletion:^(BOOL success, NSError *error) {
                    ok = success;
                    if (success) {
                        // Inject into auth manager via manual cookie path
                        // (We access the internal session property through KVC)
                        [auth setValue:session forKey:@"geminiSession"];
                        [auth setValue:@(GLAuthStateAuthenticated) forKey:@"state"];
                    } else {
                        printFail([NSString stringWithFormat:@"Bootstrap failed: %@",
                                   error.localizedDescription]);
                    }
                    dispatch_semaphore_signal(sem);
                }];
                dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC));
                if (!ok) return 3;
            }
        } else {
            if (!doAuth()) return 1;
        }

        // ── Chat ──
        GLGeminiTransport *transport = [[GLGeminiTransport alloc] init];

        if (multiTurn) {
            return interactiveSession(transport);
        }

        // Single prompt
        if (!prompt) {
            prompt = @"Hello! Please respond with a short greeting and confirm you can "
                      "see this message. Keep it under 2 sentences.";
        }

        printSep(@"Sending Test Prompt");
        GLConversation *conv = [GLConversation newConversation];
        return sendOneMessage(prompt, conv, transport);
    }
}
