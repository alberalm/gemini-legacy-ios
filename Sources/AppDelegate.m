#import "AppDelegate.h"
#import "Auth/GLAuthManager.h"
#import "UI/GLChatViewController.h"
#import "UI/GLLoginViewController.h"

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    self.window.backgroundColor = [UIColor whiteColor];

    // Check if we already have a valid auth session
    GLAuthManager *auth = [GLAuthManager sharedManager];
    UIViewController *rootVC;

    if ([auth hasStoredCredentials]) {
        // Go straight to chat — auth manager will refresh cookies in background
        GLChatViewController *chatVC = [[GLChatViewController alloc] init];
        rootVC = [[UINavigationController alloc] initWithRootViewController:chatVC];
    } else {
        // Show login flow
        GLLoginViewController *loginVC = [[GLLoginViewController alloc] init];
        rootVC = [[UINavigationController alloc] initWithRootViewController:loginVC];
    }

    self.window.rootViewController = rootVC;
    [self.window makeKeyAndVisible];
    return YES;
}

@end
