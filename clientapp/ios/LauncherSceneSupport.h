/*
 * LauncherSceneSupport.h, part of VCMI engine
 *
 * Authors: listed in file AUTHORS in main folder
 *
 * License: GNU General Public License v2.0 or later
 * Full text of license available in license.txt file, in main folder
 *
 */
#pragma once

#import <Foundation/Foundation.h>

/// Apps built with the iOS 27 SDK must use the UIScene life cycle. SDL 3 supports it,
/// but Qt 5.15 (used by the launcher) creates its window without a scene, so it would
/// never be shown. These functions bridge the launcher's window into the application
/// scene and keep its geometry in sync with the scene, e.g. when iPhone Duo is folded.
/// Nothing here touches SDL's own windows.

/// Keeps Qt's screen tracker away from UIScreen notifications unless the launcher runs.
/// Must be called first thing, for the launcher and for the game alone.
void guardQtScreenTracker(void);

/// Must be called before Qt's UIApplicationMain.
void installLauncherSceneSupport(void);

/// Undoes the launcher-only adjustments and hands the application scene over to SDL,
/// call before starting the game from the launcher.
void handOverSceneToSDL(id sdlDelegate);
