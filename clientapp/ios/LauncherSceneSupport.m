/*
 * LauncherSceneSupport.m, part of VCMI engine
 *
 * Authors: listed in file AUTHORS in main folder
 *
 * License: GNU General Public License v2.0 or later
 * Full text of license available in license.txt file, in main folder
 *
 */
#import "LauncherSceneSupport.h"

#import <UIKit/UIKit.h>

#import <objc/message.h>
#import <objc/runtime.h>

// Qt 5.15 iOS platform plugin classes, see
// https://code.qt.io/cgit/qt/qtbase.git/tree/src/plugins/platforms/ios?h=5.15
static NSString * const qtWindowClassName = @"QUIWindow";
static NSString * const qtAppDelegateClassName = @"QIOSApplicationDelegate";

static BOOL launcherActive;
// Qt creates a window per screen, the first one is for its main screen and shows the launcher.
// When it's created before the scene connects, it's attached to the scene later.
static __weak UIWindow * qtMainWindow;
// Qt shows its window while the app finishes launching, before the scene connects. A window
// shown outside of a scene can't be moved into one later (UIKit asserts), so showing it is
// postponed until the scene exists.
static BOOL qtMainWindowWantsToBeShown;

static id (*originalQtWindowInitWithFrame)(id, SEL, CGRect);
static void (*originalQtWindowSetHidden)(id, SEL, BOOL);
static void (*originalQtWindowSetScreen)(id, SEL, UIScreen *);
static void (*originalQtWindowMakeKeyAndVisible)(id, SEL);
static IMP originalScreenBounds;
// scene geometry for the UIScreen.bounds override, updated by the scene delegate so that
// the override itself never calls into UIKit (it is called by UIKit all the time,
// including while the scene is being created)
static CGRect sceneBounds;
static __weak UIScreen * sceneScreen;
static __weak UIScreen * mainScreen;
static BOOL readingSceneGeometry;

static id sdlSceneDelegate;

static UIWindowScene * applicationScene(void)
{
	UIWindowScene * inactiveScene = nil;
	for (UIScene * scene in UIApplication.sharedApplication.connectedScenes)
	{
		if (![scene isKindOfClass:UIWindowScene.class] || ![scene.session.role isEqualToString:UIWindowSceneSessionRoleApplication])
			continue;
		if (scene.activationState == UISceneActivationStateForegroundActive)
			return (UIWindowScene *)scene;
		if (!inactiveScene)
			inactiveScene = (UIWindowScene *)scene;
	}
	return inactiveScene;
}

static void attachQtWindowToScene(UIWindowScene * scene)
{
	UIWindow * window = qtMainWindow;
	if (!window)
		return;

	if (window.windowScene != scene)
		window.windowScene = scene;

	CGRect bounds = scene.coordinateSpace.bounds;
	if (!CGRectEqualToRect(window.frame, bounds))
		window.frame = bounds;

	if (qtMainWindowWantsToBeShown)
	{
		qtMainWindowWantsToBeShown = NO;
		originalQtWindowSetHidden(window, @selector(setHidden:), NO);
		originalQtWindowMakeKeyAndVisible(window, @selector(makeKeyAndVisible));
	}
}

// Qt sizes its screen (and so the launcher layout) from UIScreen and updates it when the screen
// mode changes. Tell it to look again after the scene geometry changed, e.g. iPhone Duo was folded.
static void notifyQtAboutScreenChange(UIWindowScene * scene)
{
	if (!qtMainWindow)
		return; // Qt's screens don't exist yet, its tracker asserts on unknown screens

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
	NSArray<UIScreen *> * knownScreens = UIScreen.screens;
	NSMutableSet<UIScreen *> * screens = [NSMutableSet setWithObject:UIScreen.mainScreen];
#pragma clang diagnostic pop
	if (scene.screen && [knownScreens containsObject:scene.screen])
		[screens addObject:scene.screen];

	for (UIScreen * screen in screens)
		[NSNotificationCenter.defaultCenter postNotificationName:UIScreenModeDidChangeNotification object:screen];
}

static void updateSceneGeometry(UIWindowScene * scene)
{
	readingSceneGeometry = YES;
	sceneBounds = scene.coordinateSpace.bounds;
	sceneScreen = scene.screen;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
	mainScreen = UIScreen.mainScreen;
#pragma clang diagnostic pop
	readingSceneGeometry = NO;
}

static void sceneGeometryChanged(UIWindowScene * scene)
{
	if (!launcherActive)
		return;
	updateSceneGeometry(scene);
	attachQtWindowToScene(scene);
	notifyQtAboutScreenChange(scene);
}

@interface VCMILauncherSceneDelegate : UIResponder <UIWindowSceneDelegate>
@end

// Qt 5.15 runs main() - creating and showing its windows - when the app finishes launching,
// which is before the scene connects. Run it once the scene exists instead.
static NSString * const qtLaunchTrackerClassName = @"QIOSApplicationStateTracker";
static BOOL qtMainStarted;
// Qt created its screens: main() ran up to the event loop, which returns control here
static BOOL qtScreensExist;

static void startQtMain(void)
{
	if (qtMainStarted)
		return;
	qtMainStarted = YES;

	Class tracker = NSClassFromString(qtLaunchTrackerClassName);
	SEL selector = @selector(applicationDidFinishLaunching:);
	NSNotification * notification = [NSNotification notificationWithName:UIApplicationDidFinishLaunchingNotification object:UIApplication.sharedApplication];
	((void (*)(id, SEL, NSNotification *))objc_msgSend)(tracker, selector, notification);
	qtScreensExist = YES;
}

@implementation VCMILauncherSceneDelegate

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions
{
	if ([scene isKindOfClass:UIWindowScene.class])
		sceneGeometryChanged((UIWindowScene *)scene);

	// after the scene finished connecting, from a plain run loop pass
	dispatch_async(dispatch_get_main_queue(), ^{
		startQtMain();
	});
}

- (void)sceneDidBecomeActive:(UIScene *)scene
{
	if ([scene isKindOfClass:UIWindowScene.class])
		sceneGeometryChanged((UIWindowScene *)scene);

	dispatch_async(dispatch_get_main_queue(), ^{
		startQtMain();
	});
}

- (void)windowScene:(UIWindowScene *)windowScene didUpdateEffectiveGeometry:(UIWindowSceneGeometry *)previousEffectiveGeometry API_AVAILABLE(ios(26.0))
{
	sceneGeometryChanged(windowScene);
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-implementations"
// replaced by the method above since iOS 26
- (void)windowScene:(UIWindowScene *)windowScene didUpdateCoordinateSpace:(id<UICoordinateSpace>)previousCoordinateSpace interfaceOrientation:(UIInterfaceOrientation)previousInterfaceOrientation traitCollection:(UITraitCollection *)previousTraitCollection
{
	sceneGeometryChanged(windowScene);
}
#pragma clang diagnostic pop

@end

static UISceneConfiguration * launcherSceneConfiguration(id self, SEL _cmd, UIApplication * application, UISceneSession * session, UISceneConnectionOptions * options)
{
	UISceneConfiguration * configuration = [[UISceneConfiguration alloc] initWithName:@"VCMI Launcher" sessionRole:session.role];
	configuration.delegateClass = VCMILauncherSceneDelegate.class;
	return configuration;
}

static id qtWindowInitWithFrame(id self, SEL _cmd, CGRect frame)
{
	self = originalQtWindowInitWithFrame(self, _cmd, frame);
	if (self && launcherActive && !qtMainWindow)
	{
		qtMainWindow = self;
		UIWindowScene * scene = applicationScene();
		if (scene)
		{
			updateSceneGeometry(scene);
			attachQtWindowToScene(scene);
		}
	}
	return self;
}

static BOOL isLauncherWindowWithoutScene(UIWindow * window)
{
	if (!launcherActive || window != qtMainWindow || window.windowScene)
		return NO;
	UIWindowScene * scene = applicationScene();
	if (scene)
	{
		attachQtWindowToScene(scene);
		return NO;
	}
	return YES;
}

static void qtWindowSetHidden(UIWindow * self, SEL _cmd, BOOL hidden)
{
	if (isLauncherWindowWithoutScene(self))
	{
		qtMainWindowWantsToBeShown = !hidden;
		return;
	}
	originalQtWindowSetHidden(self, _cmd, hidden);
}

static void qtWindowMakeKeyAndVisible(UIWindow * self, SEL _cmd)
{
	if (isLauncherWindowWithoutScene(self))
	{
		qtMainWindowWantsToBeShown = YES;
		return;
	}
	originalQtWindowMakeKeyAndVisible(self, _cmd);
}

// Qt assigns the screen before showing the window, with scenes the window gets it from its scene
static void qtWindowSetScreen(UIWindow * self, SEL _cmd, UIScreen * screen)
{
	if (launcherActive && self == qtMainWindow)
		return;
	originalQtWindowSetScreen(self, _cmd, screen);
}

// Qt takes the screen geometry from UIScreen.bounds, but on iPhone Duo the scene can be on a
// different display than the main screen. Report the scene size instead, once Qt's window exists.
static CGRect screenBounds(UIScreen * self, SEL _cmd)
{
	CGRect result = ((CGRect (*)(id, SEL))originalScreenBounds)(self, _cmd);
	if (!launcherActive || !qtMainWindow || readingSceneGeometry || CGRectIsEmpty(sceneBounds))
		return result;
	if (self == sceneScreen || self == mainScreen)
		return sceneBounds;
	return result;
}

/// replaces the implementation of a method in this exact class, adding an override if it's inherited
static IMP replaceMethod(Class cls, SEL selector, IMP replacement)
{
	Method method = class_getInstanceMethod(cls, selector);
	NSCAssert(method, @"%@ doesn't respond to %@", cls, NSStringFromSelector(selector));
	IMP original = method_getImplementation(method);
	if (!class_addMethod(cls, selector, replacement, method_getTypeEncoding(method)))
		method_setImplementation(method, replacement);
	return original;
}

// Qt's screen tracker observes UIScreen notifications from the moment the app loads, also when
// only the game runs. iOS 27 posts them while creating the scene, before Qt has any screens
// (or with Qt not running at all), and Qt dereferences null then. Forward them only while
// the launcher runs.
static IMP originalQtScreenConnected;
static IMP originalQtScreenDisconnected;
static IMP originalQtScreenModeChanged;

static BOOL qtHandlesScreens(void)
{
	return launcherActive && qtScreensExist;
}

static void qtScreenConnected(id self, SEL _cmd, NSNotification * notification)
{
	if (qtHandlesScreens())
		((void (*)(id, SEL, NSNotification *))originalQtScreenConnected)(self, _cmd, notification);
}

static void qtScreenDisconnected(id self, SEL _cmd, NSNotification * notification)
{
	if (qtHandlesScreens())
		((void (*)(id, SEL, NSNotification *))originalQtScreenDisconnected)(self, _cmd, notification);
}

static void qtScreenModeChanged(id self, SEL _cmd, NSNotification * notification)
{
	if (qtHandlesScreens())
		((void (*)(id, SEL, NSNotification *))originalQtScreenModeChanged)(self, _cmd, notification);
}

void guardQtScreenTracker(void)
{
	Class tracker = NSClassFromString(@"QIOSScreenTracker");
	NSCAssert(tracker, @"Qt screen tracker not found");
	if (!tracker || originalQtScreenModeChanged)
		return;

	Class trackerMeta = object_getClass(tracker);
	originalQtScreenConnected = replaceMethod(trackerMeta, @selector(screenConnected:), (IMP)qtScreenConnected);
	originalQtScreenDisconnected = replaceMethod(trackerMeta, @selector(screenDisconnected:), (IMP)qtScreenDisconnected);
	originalQtScreenModeChanged = replaceMethod(trackerMeta, @selector(screenModeChanged:), (IMP)qtScreenModeChanged);
}

void installLauncherSceneSupport(void)
{
	Class qtWindowClass = NSClassFromString(qtWindowClassName);
	Class qtAppDelegateClass = NSClassFromString(qtAppDelegateClassName);
	NSCAssert(qtWindowClass && qtAppDelegateClass, @"Qt iOS platform classes not found");
	if (!qtWindowClass || !qtAppDelegateClass)
		return;

	launcherActive = YES;

	Class qtLaunchTracker = NSClassFromString(qtLaunchTrackerClassName);
	NSCAssert(qtLaunchTracker && [qtLaunchTracker respondsToSelector:@selector(applicationDidFinishLaunching:)], @"Qt launch tracker not found");
	if (qtLaunchTracker && [qtLaunchTracker respondsToSelector:@selector(applicationDidFinishLaunching:)])
		[NSNotificationCenter.defaultCenter removeObserver:qtLaunchTracker name:UIApplicationDidFinishLaunchingNotification object:nil];

	// lets UIKit know which scene delegate to use, Qt's app delegate doesn't support scenes
	SEL configurationSelector = @selector(application:configurationForConnectingSceneSession:options:);
	struct objc_method_description configurationMethod = protocol_getMethodDescription(@protocol(UIApplicationDelegate), configurationSelector, NO, YES);
	class_addMethod(qtAppDelegateClass, configurationSelector, (IMP)launcherSceneConfiguration, configurationMethod.types);

	originalQtWindowInitWithFrame = (id (*)(id, SEL, CGRect))replaceMethod(qtWindowClass, @selector(initWithFrame:), (IMP)qtWindowInitWithFrame);
	originalQtWindowSetHidden = (void (*)(id, SEL, BOOL))replaceMethod(qtWindowClass, @selector(setHidden:), (IMP)qtWindowSetHidden);
	originalQtWindowMakeKeyAndVisible = (void (*)(id, SEL))replaceMethod(qtWindowClass, @selector(makeKeyAndVisible), (IMP)qtWindowMakeKeyAndVisible);
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
	originalQtWindowSetScreen = (void (*)(id, SEL, UIScreen *))replaceMethod(qtWindowClass, @selector(setScreen:), (IMP)qtWindowSetScreen);
#pragma clang diagnostic pop
	originalScreenBounds = replaceMethod(UIScreen.class, @selector(bounds), (IMP)screenBounds);
}

void handOverSceneToSDL(id sdlDelegate)
{
	if (launcherActive)
	{
		launcherActive = NO;
		replaceMethod(UIScreen.class, @selector(bounds), originalScreenBounds);
		qtMainWindow = nil;
	}

	// SDL 3 gets lifecycle and geometry events through its scene delegate
	if (![sdlDelegate conformsToProtocol:@protocol(UIWindowSceneDelegate)])
		return;

	UIWindowScene * scene = applicationScene();
	if (!scene)
		return;

	sdlSceneDelegate = sdlDelegate;
	scene.delegate = sdlDelegate;
}
