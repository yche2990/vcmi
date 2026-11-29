/*
 * iOS_utils.h, part of VCMI engine
 *
 * Authors: listed in file AUTHORS in main folder
 *
 * License: GNU General Public License v2.0 or later
 * Full text of license available in license.txt file, in main folder
 *
 */
#pragma once

#include <TargetConditionals.h>
#include <string>

#ifdef __OBJC__
@class UIViewController;
@class UIWindowScene;
#endif

#pragma GCC visibility push(default)
namespace iOS_utils
{
#ifdef __OBJC__
// foreground scene of the application role, nil before the first scene connects
UIWindowScene *applicationWindowScene();
// root view controller of the key window, to present system view controllers from
UIViewController *rootViewController();
#endif

const char *documentsPath();
const char *cachesPath();

// share file using system share sheet (e.g. Mail app)
void shareFile(const std::string & filePath);

std::string iphoneHardwareId();

#if TARGET_OS_SIMULATOR
const char *hostApplicationSupportPath();
#endif

const char *bundlePath();
const char *frameworksPath();

const char *bundleIdentifier();

bool isOsVersionAtLeast(unsigned int osMajorVersion);
void keepScreenOn(bool isEnabled);
bool isIPad();
// whether the app currently has a regular-width layout, e.g. iPad or unfolded iPhone Duo
bool isRegularWidth();
// screens and scene geometry, for logs
std::string describeScreens();
// whether the app's scene is in the background, where iOS does not run the GPU work it is given
bool isSceneInBackground();
// asks the app's windows to lay out their views now, so SDL's Metal view takes up a size change at once
void refreshWindowLayout();
bool isTestFlightBuild();
}
#pragma GCC visibility pop
