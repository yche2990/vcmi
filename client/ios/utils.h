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

/// Asks iOS (26 or later) to let the turns of the other players go on while the app is in the
/// background, as a task whose progress the system shows. Call it right after the player ends
/// the turn - iOS only accepts such a task while the app is on screen, in reply to the player.
void beginBackgroundTurns(int totalTurns, const std::string & title, const std::string & subtitle);
void updateBackgroundTurns(int finishedTurns, const std::string & subtitle);
/// Ends the task. With a notification text, tells the player it is their turn, if the app is in the background.
void endBackgroundTurns(const std::string & notificationText, bool appInBackground);

/// The same task for an automatic battle the player started: begun only when no turns task runs
/// already, and ended by endBackgroundBattle only if it was begun here.
void beginBackgroundBattle(const std::string & title, const std::string & subtitle);
void endBackgroundBattle(const std::string & notificationText, bool appInBackground);
}
