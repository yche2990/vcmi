/*
 * iOS_utils.mm, part of VCMI engine
 *
 * Authors: listed in file AUTHORS in main folder
 *
 * License: GNU General Public License v2.0 or later
 * Full text of license available in license.txt file, in main folder
 *
 */

#include "iOS_utils.h"

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <MobileCoreServices/MobileCoreServices.h>
#import <objc/message.h>
#import <sys/utsname.h>

namespace
{
NSString *standardPathNative(NSSearchPathDirectory directory)
{
	return [NSFileManager.defaultManager URLForDirectory:directory inDomain:NSUserDomainMask appropriateForURL:nil create:NO error:NULL].path;
}
const char *standardPath(NSSearchPathDirectory directory) { return standardPathNative(directory).fileSystemRepresentation; }
}


namespace iOS_utils
{
UIWindowScene *applicationWindowScene()
{
	UIWindowScene *inactiveScene = nil;
	for (UIScene *scene in UIApplication.sharedApplication.connectedScenes)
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

UIViewController *rootViewController()
{
	UIWindowScene *scene = applicationWindowScene();
	if (scene)
	{
		if (scene.keyWindow.rootViewController)
			return scene.keyWindow.rootViewController;
		for (UIWindow *window in scene.windows)
			if (!window.hidden && window.rootViewController)
				return window.rootViewController;
	}
	return nil;
}

const char *documentsPath() { return standardPath(NSDocumentDirectory); }
const char *cachesPath() { return standardPath(NSCachesDirectory); }

#if TARGET_OS_SIMULATOR
const char *hostApplicationSupportPath()
{
	static NSString *applicationSupportPath;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		auto cachesPath = standardPathNative(NSCachesDirectory);
		auto afterMacOsHomeDirPos = [cachesPath rangeOfString:@"Library/Developer"].location;
		NSCAssert(afterMacOsHomeDirPos != NSNotFound, @"simulator directory location is not under user's home directory: %@", cachesPath);
		applicationSupportPath = [[cachesPath substringToIndex:afterMacOsHomeDirPos] stringByAppendingPathComponent:@"Library/Application Support/vcmi"].stringByResolvingSymlinksInPath;
	});
	return applicationSupportPath.fileSystemRepresentation;
}
#endif

const char *bundlePath() { return NSBundle.mainBundle.bundlePath.fileSystemRepresentation; }
const char *frameworksPath() { return NSBundle.mainBundle.privateFrameworksPath.fileSystemRepresentation; }

const char *bundleIdentifier() { return NSBundle.mainBundle.bundleIdentifier.UTF8String; }

bool isOsVersionAtLeast(unsigned int osMajorVersion)
{
	return NSProcessInfo.processInfo.operatingSystemVersion.majorVersion >= osMajorVersion;
}

void keepScreenOn(bool isEnabled)
{
	UIApplication.sharedApplication.idleTimerDisabled = isEnabled ? YES : NO;
}

bool isIPad()
{
	return UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad;
}

bool isRegularWidth()
{
	UIWindowScene *scene = applicationWindowScene();
	if (scene)
		return scene.traitCollection.horizontalSizeClass == UIUserInterfaceSizeClassRegular;
	return isIPad();
}

// the Metal layer is looked up by name, so that this library does not have to link QuartzCore
static bool isMetalLayer(CALayer *layer)
{
	Class metalLayerClass = NSClassFromString(@"CAMetalLayer");
	return metalLayerClass != nil && [layer isKindOfClass:metalLayerClass];
}

std::string describeScreens()
{
	NSMutableString *result = [NSMutableString string];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
	UIScreen *mainScreen = UIScreen.mainScreen;
	for (UIScreen *screen in UIScreen.screens)
		[result appendFormat:@"screen %p%@: bounds %@, native %@, scale %.2f; ", screen, screen == mainScreen ? @" (main)" : @"",
			NSStringFromCGRect(screen.bounds), NSStringFromCGRect(screen.nativeBounds), screen.nativeScale];
#pragma clang diagnostic pop
	UIWindowScene *scene = applicationWindowScene();
	if (scene)
		[result appendFormat:@"scene on screen %p: bounds %@, width class %ld, state %ld",
			scene.screen, NSStringFromCGRect(scene.coordinateSpace.bounds), (long)scene.traitCollection.horizontalSizeClass, (long)scene.activationState];
	else
		[result appendString:@"no scene"];
	// where the views that show the picture actually are - the picture came out shifted after folding
	if (scene)
		for (UIWindow *window in scene.windows)
		{
			[result appendFormat:@"; window frame %@", NSStringFromCGRect(window.frame)];
			UIView *view = window.rootViewController.view;
			for (UIView *candidate in (view ? [@[view] arrayByAddingObjectsFromArray:view.subviews] : @[]))
			{
				[result appendFormat:@", view %@ frame %@", NSStringFromClass(candidate.class), NSStringFromCGRect(candidate.frame)];
				if (isMetalLayer(candidate.layer))
					[result appendFormat:@" metal layer frame %@ drawable %@", NSStringFromCGRect(candidate.layer.frame), NSStringFromCGSize([[candidate.layer valueForKey:@"drawableSize"] CGSizeValue])];
			}
		}
	return result.UTF8String;
}

bool isSceneInBackground()
{
	UIWindowScene *scene = applicationWindowScene();
	return scene != nil && scene.activationState == UISceneActivationStateBackground;
}

static void layoutViewTree(UIView *view)
{
	[view setNeedsLayout];
	[view layoutIfNeeded];
	for (UIView *subview in view.subviews)
		layoutViewTree(subview);
}

void refreshWindowLayout()
{
	UIWindowScene *scene = applicationWindowScene();
	if (!scene)
		return;
	// After folding, the window can keep the frame it had on the other display while everything
	// else already reports the new size, so the picture is shown shifted until the next rotation
	const CGRect sceneBounds = scene.coordinateSpace.bounds;
	for (UIWindow *window in scene.windows)
	{
		if (!CGRectEqualToRect(window.frame, sceneBounds))
			window.frame = sceneBounds;
		UIView *root = window.rootViewController.view;
		if (root && !CGRectEqualToRect(root.frame, window.bounds))
			root.frame = window.bounds;
		layoutViewTree(window);
		for (UIView *candidate in (root ? [@[root] arrayByAddingObjectsFromArray:root.subviews] : @[]))
		{
			if (!isMetalLayer(candidate.layer))
				continue;
			const CGFloat scale = candidate.contentScaleFactor;
			const CGSize wanted = CGSizeMake(candidate.bounds.size.width * scale, candidate.bounds.size.height * scale);
			if (!CGSizeEqualToSize([[candidate.layer valueForKey:@"drawableSize"] CGSizeValue], wanted))
				[candidate.layer setValue:[NSValue valueWithCGSize:wanted] forKey:@"drawableSize"];
		}
	}
}

bool isTestFlightBuild()
{
	// side-loaded builds may report the same receipt path without the file
	NSURL * receiptURL = NSBundle.mainBundle.appStoreReceiptURL;
	return [receiptURL.lastPathComponent isEqualToString:@"sandboxReceipt"] && [NSFileManager.defaultManager fileExistsAtPath:receiptURL.path];
}

void shareFile(const std::string & filePath)
{
	NSString *nsPath = [NSString stringWithUTF8String:filePath.c_str()];
	if (nsPath == nil)
		return;

	NSURL *url = [NSURL fileURLWithPath:nsPath];
	if (!url) return;

	NSArray *items = @[url];
	UIActivityViewController *controller = [[UIActivityViewController alloc] initWithActivityItems:items applicationActivities:nil];

	UIViewController *root = rootViewController();
	if (!root)
		return;
	if (root.presentedViewController != nil)
		[root.presentedViewController presentViewController:controller animated:YES completion:nil];
	else
		[root presentViewController:controller animated:YES completion:nil];
}

std::string iphoneHardwareId()
{
    struct utsname systemInfo;
    uname(&systemInfo);
    return std::string(systemInfo.machine);
}
}
