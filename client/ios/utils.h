/*
 * utils.h, part of VCMI engine
 *
 * Authors: listed in file AUTHORS in main folder
 *
 * License: GNU General Public License v2.0 or later
 * Full text of license available in license.txt file, in main folder
 *
 */
#pragma once

namespace iOS_utils
{
double screenScale();

void showLoadingIndicator();
void hideLoadingIndicator();

void hapticFeedback();

/// Periodically records how much memory the app uses and how much iOS still allows it, so that
/// a termination by the system for using too much memory (which leaves no crash report) can be told apart
void startMemoryLogging();
}
