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
// see qtSafeAreaInsets()
static IMP originalQtSafeAreaInsets;
static UIEdgeInsets qtSafeAreaInsets(UIView * self, SEL _cmd);

static id (*originalQtWindowInitWithFrame)(id, SEL, CGRect);
static void (*originalQtWindowSetHidden)(id, SEL, BOOL);
static void (*originalQtWindowSetScreen)(id, SEL, UIScreen *);
static void (*originalQtWindowMakeKeyAndVisible)(id, SEL);
static IMP originalScreenBounds;
// main screen for the UIScreen.bounds override, cached so the override doesn't have to ask UIKit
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
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
	mainScreen = UIScreen.mainScreen;
#pragma clang diagnostic pop
	readingSceneGeometry = NO;
}

// Geometry log for checking the launcher layout on devices like iPhone Duo,
// written to Documents/launcher-geometry.txt (visible in the Files app)
static void logLauncherGeometry(NSString * reason)
{
	NSMutableString * text = [NSMutableString stringWithFormat:@"%@ %@\n", [NSDate date], reason];
	readingSceneGeometry = YES; // raw values, without the bounds override
	UIWindow * window = qtMainWindow;
	UIWindowScene * scene = window.windowScene;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
	for (UIScreen * screen in UIScreen.screens)
		[text appendFormat:@"  screen %p%@ bounds %@ appFrame %@ native %@ scale %.2f\n", screen, screen == UIScreen.mainScreen ? @" main" : @"",
			NSStringFromCGRect(screen.bounds), NSStringFromCGRect(screen.applicationFrame), NSStringFromCGRect(screen.nativeBounds), screen.nativeScale];
#pragma clang diagnostic pop
	if (scene)
		[text appendFormat:@"  scene screen %p bounds %@ orientation %ld\n", scene.screen, NSStringFromCGRect(scene.coordinateSpace.bounds), (long)scene.effectiveGeometry.interfaceOrientation];
	if (window)
	{
		[text appendFormat:@"  window frame %@ hidden %d key %d safe %@\n", NSStringFromCGRect(window.frame), window.hidden, window.isKeyWindow, NSStringFromUIEdgeInsets(window.safeAreaInsets)];
		if (originalQtSafeAreaInsets)
			[text appendFormat:@"  safe area for Qt %@\n", NSStringFromUIEdgeInsets(qtSafeAreaInsets(window, NSSelectorFromString(@"qt_safeAreaInsets")))];
		UIView * rootView = window.rootViewController.view;
		[text appendFormat:@"  root view %@ frame %@\n", NSStringFromClass(rootView.class), NSStringFromCGRect(rootView.frame)];
		for (UIView * view in rootView.subviews)
			[text appendFormat:@"    %@ frame %@ hidden %d\n", NSStringFromClass(view.class), NSStringFromCGRect(view.frame), view.hidden];
	}
	readingSceneGeometry = NO;

	NSURL * documents = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
	NSURL * file = [documents URLByAppendingPathComponent:@"launcher-geometry.txt"];
	NSFileHandle * handle = [NSFileHandle fileHandleForWritingToURL:file error:nil];
	if (!handle)
	{
		[text writeToURL:file atomically:NO encoding:NSUTF8StringEncoding error:nil];
		return;
	}
	[handle seekToEndOfFile];
	[handle writeData:[text dataUsingEncoding:NSUTF8StringEncoding]];
	[handle closeFile];
}

// also after Qt had the time to lay out again
static void logLauncherGeometryLater(NSString * reason)
{
	logLauncherGeometry(reason);
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
		if (launcherActive)
			logLauncherGeometry([reason stringByAppendingString:@" +1.5s"]);
	});
}

static void sceneGeometryChanged(UIWindowScene * scene)
{
	if (!launcherActive)
		return;
	updateSceneGeometry(scene);
	attachQtWindowToScene(scene);
	notifyQtAboutScreenChange(scene);
	logLauncherGeometryLater(@"scene geometry");
}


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
	logLauncherGeometryLater(@"Qt started");
}

// One scene delegate class serves both the launcher and the game: SDL's. UIKit remembers the
// scene configuration of the previous launch, so the class can't differ between launching the
// game directly and launching the launcher. While the launcher runs, SDL's scene delegate
// methods are replaced with the launcher's own handling. SDL takes over when the game starts.
static NSString * const sdlSceneDelegateClassName = @"SDLUIKitSceneDelegate";
static IMP originalSdlWillConnect;
static IMP originalSdlDidBecomeActive;
static IMP originalSdlWillResignActive;
static IMP originalSdlWillEnterForeground;
static IMP originalSdlDidEnterBackground;
static IMP originalSdlDidUpdateGeometry;

static void launcherSceneWillConnect(id self, SEL _cmd, UIScene * scene, UISceneSession * session, UISceneConnectionOptions * options)
{
	if (!launcherActive)
	{
		((void (*)(id, SEL, UIScene *, UISceneSession *, UISceneConnectionOptions *))originalSdlWillConnect)(self, _cmd, scene, session, options);
		return;
	}

	if ([scene isKindOfClass:UIWindowScene.class])
		sceneGeometryChanged((UIWindowScene *)scene);

	// after the scene finished connecting, from a plain run loop pass
	dispatch_async(dispatch_get_main_queue(), ^{
		startQtMain();
	});
}

static void launcherSceneDidBecomeActive(id self, SEL _cmd, UIScene * scene)
{
	if (!launcherActive)
	{
		((void (*)(id, SEL, UIScene *))originalSdlDidBecomeActive)(self, _cmd, scene);
		return;
	}

	if ([scene isKindOfClass:UIWindowScene.class])
		sceneGeometryChanged((UIWindowScene *)scene);

	dispatch_async(dispatch_get_main_queue(), ^{
		startQtMain();
	});
}

// Qt follows the application state through UIApplication notifications
static void launcherSceneWillResignActive(id self, SEL _cmd, UIScene * scene)
{
	if (!launcherActive)
		((void (*)(id, SEL, UIScene *))originalSdlWillResignActive)(self, _cmd, scene);
}

static void launcherSceneWillEnterForeground(id self, SEL _cmd, UIScene * scene)
{
	if (!launcherActive)
		((void (*)(id, SEL, UIScene *))originalSdlWillEnterForeground)(self, _cmd, scene);
}

static void launcherSceneDidEnterBackground(id self, SEL _cmd, UIScene * scene)
{
	if (!launcherActive)
		((void (*)(id, SEL, UIScene *))originalSdlDidEnterBackground)(self, _cmd, scene);
}

static void launcherSceneDidUpdateGeometry(id self, SEL _cmd, UIWindowScene * scene, UIWindowSceneGeometry * previousGeometry)
{
	if (launcherActive)
		sceneGeometryChanged(scene);
	else if (originalSdlDidUpdateGeometry)
		((void (*)(id, SEL, UIWindowScene *, UIWindowSceneGeometry *))originalSdlDidUpdateGeometry)(self, _cmd, scene, previousGeometry);
}

// replaced by the method above since iOS 26, SDL doesn't implement it
static void launcherSceneDidUpdateCoordinateSpace(id self, SEL _cmd, UIWindowScene * scene, id<UICoordinateSpace> previousCoordinateSpace, UIInterfaceOrientation previousOrientation, UITraitCollection * previousTraits)
{
	if (launcherActive)
		sceneGeometryChanged(scene);
}

static UISceneConfiguration * launcherSceneConfiguration(id self, SEL _cmd, UIApplication * application, UISceneSession * session, UISceneConnectionOptions * options)
{
	UISceneConfiguration * configuration = [[UISceneConfiguration alloc] initWithName:@"Default Configuration" sessionRole:session.role];
	configuration.delegateClass = NSClassFromString(sdlSceneDelegateClassName);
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

// Qt takes the screen geometry from UIScreen.bounds and limits it to UIScreen.applicationFrame, but
// on iPhone Duo the scene can be on a different display than the main screen, and the application
// frame doesn't follow the scene. Report the current scene size instead, once Qt's window exists.
static IMP originalQtApplicationFrame;

static BOOL launcherSceneBounds(UIScreen * screen, CGRect * bounds)
{
	if (!launcherActive || readingSceneGeometry)
		return NO;
	UIWindow * window = qtMainWindow;
	UIWindowScene * scene = window.windowScene;
	if (!scene || (screen != scene.screen && screen != mainScreen))
		return NO;

	readingSceneGeometry = YES; // the scene's coordinate space may be backed by the screen itself
	CGRect result = scene.coordinateSpace.bounds;
	readingSceneGeometry = NO;
	if (CGRectIsEmpty(result))
		return NO;
	*bounds = result;
	return YES;
}

static CGRect screenBounds(UIScreen * self, SEL _cmd)
{
	CGRect result;
	if (launcherSceneBounds(self, &result))
		return result;
	return ((CGRect (*)(id, SEL))originalScreenBounds)(self, _cmd);
}

static CGRect qtApplicationFrame(UIScreen * self, SEL _cmd)
{
	CGRect result;
	if (launcherSceneBounds(self, &result))
		return result;
	return ((CGRect (*)(id, SEL))originalQtApplicationFrame)(self, _cmd);
}

// Qt limits its screen's available geometry (and so the maximized launcher window) by the safe
// area of its window. The launcher runs in landscape, where the top and bottom insets are status
// bar and home indicator space rather than cutouts: on iPhone Duo they're reported for both displays
// and pushed the whole launcher down. Keep only the side insets, which avoid the camera cutout.
static UIEdgeInsets qtSafeAreaInsets(UIView * self, SEL _cmd)
{
	UIEdgeInsets insets = ((UIEdgeInsets (*)(id, SEL))originalQtSafeAreaInsets)(self, _cmd);
	if (launcherActive && self == qtMainWindow)
	{
		insets.top = 0;
		insets.bottom = 0;
	}
	return insets;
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
	// Qt's own category method on UIView, overridden for Qt's window class only
	if (class_getInstanceMethod(qtWindowClass, NSSelectorFromString(@"qt_safeAreaInsets")))
		originalQtSafeAreaInsets = replaceMethod(qtWindowClass, NSSelectorFromString(@"qt_safeAreaInsets"), (IMP)qtSafeAreaInsets);
	originalScreenBounds = replaceMethod(UIScreen.class, @selector(bounds), (IMP)screenBounds);
	// Qt's own category method, so this affects only Qt
	if (class_getInstanceMethod(UIScreen.class, NSSelectorFromString(@"qt_applicationFrame")))
		originalQtApplicationFrame = replaceMethod(UIScreen.class, NSSelectorFromString(@"qt_applicationFrame"), (IMP)qtApplicationFrame);

	Class sdlSceneDelegateClass = NSClassFromString(sdlSceneDelegateClassName);
	NSCAssert(sdlSceneDelegateClass, @"SDL scene delegate not found");
	if (!sdlSceneDelegateClass)
		return;
	originalSdlWillConnect = replaceMethod(sdlSceneDelegateClass, @selector(scene:willConnectToSession:options:), (IMP)launcherSceneWillConnect);
	originalSdlDidBecomeActive = replaceMethod(sdlSceneDelegateClass, @selector(sceneDidBecomeActive:), (IMP)launcherSceneDidBecomeActive);
	originalSdlWillResignActive = replaceMethod(sdlSceneDelegateClass, @selector(sceneWillResignActive:), (IMP)launcherSceneWillResignActive);
	originalSdlWillEnterForeground = replaceMethod(sdlSceneDelegateClass, @selector(sceneWillEnterForeground:), (IMP)launcherSceneWillEnterForeground);
	originalSdlDidEnterBackground = replaceMethod(sdlSceneDelegateClass, @selector(sceneDidEnterBackground:), (IMP)launcherSceneDidEnterBackground);

	SEL geometrySelector = @selector(windowScene:didUpdateEffectiveGeometry:);
	if (class_getInstanceMethod(sdlSceneDelegateClass, geometrySelector))
		originalSdlDidUpdateGeometry = replaceMethod(sdlSceneDelegateClass, geometrySelector, (IMP)launcherSceneDidUpdateGeometry);
	else
		class_addMethod(sdlSceneDelegateClass, geometrySelector, (IMP)launcherSceneDidUpdateGeometry, "v@:@@");

	SEL coordinateSpaceSelector = @selector(windowScene:didUpdateCoordinateSpace:interfaceOrientation:traitCollection:);
	class_addMethod(sdlSceneDelegateClass, coordinateSpaceSelector, (IMP)launcherSceneDidUpdateCoordinateSpace, "v@:@@q@");
}

void handOverSceneToSDL(id sdlDelegate)
{
	if (launcherActive)
	{
		launcherActive = NO;
		replaceMethod(UIScreen.class, @selector(bounds), originalScreenBounds);
		if (originalQtApplicationFrame)
			replaceMethod(UIScreen.class, NSSelectorFromString(@"qt_applicationFrame"), originalQtApplicationFrame);
		qtMainWindow = nil;
	}

	// SDL 3 gets lifecycle and geometry events through its scene delegate. The scene normally
	// already has one (with the launcher handling switched off above), otherwise use the given one.
	UIWindowScene * scene = applicationScene();
	if (!scene || [scene.delegate isKindOfClass:NSClassFromString(sdlSceneDelegateClassName)])
		return;
	if (![sdlDelegate conformsToProtocol:@protocol(UIWindowSceneDelegate)])
		return;

	sdlSceneDelegate = sdlDelegate;
	scene.delegate = sdlDelegate;
}
