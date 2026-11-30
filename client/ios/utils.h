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
/// Writes a line with the memory used right now, named after what just happened (loading done, game started...)
void logMemoryStage(const std::string & stage);


/// The save made on leaving for the background, offered again on the next launch if the system closed the app
/// in the background meanwhile. Forgotten when the player comes back to the running game.
void rememberResumeSave(const std::string & savePath);

/// Asks iOS for time to finish work after the app left the screen: waits until done() is true (then calls onDone)
/// or the time runs out, whichever comes first. Main thread only.
void holdUntil(std::function<bool()> done, std::function<void()> onDone);
void forgetResumeSave();
/// Returns the remembered save (empty if none) and forgets it
std::string takeResumeSave();

/// Asks iOS (26 or later) to let the turns of the other players go on while the app is in the
/// background, as a task whose progress the system shows. Call it right after the player ends
/// the turn - iOS only accepts such a task while the app is on screen, in reply to the player.
void beginBackgroundTurns(int totalTurns, const std::string & title, const std::string & subtitle);
void updateBackgroundTurns(int finishedTurns, const std::string & subtitle);
/// Ends the task. With a notification text, tells the player it is their turn, if the app is in the background.
void endBackgroundTurns(const std::string & notificationText, bool appInBackground);

/// The same task for a job the player started (an automatic battle, preparing a new game): begun only
/// when no task runs already, and ended by endBackgroundJob only if it was begun here.
void beginBackgroundJob(const std::string & title, const std::string & subtitle);
void endBackgroundJob(const std::string & notificationText, bool appInBackground);
}
