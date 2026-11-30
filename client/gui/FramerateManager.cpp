/*
 * FramerateManager.cpp, part of VCMI engine
 *
 * Authors: listed in file AUTHORS in main folder
 *
 * License: GNU General Public License v2.0 or later
 * Full text of license available in license.txt file, in main folder
 *
 */

#include "StdInc.h"
#include "FramerateManager.h"

#include "../../lib/CConfigHandler.h"

FramerateManager::FramerateManager(int targetFrameRate)
	: targetFrameTime(Duration(std::chrono::seconds(1)) / targetFrameRate)
	, lastFrameIndex(0)
	, lastFrameTimes({})
	, lastTimePoint(Clock::now())
	, vsyncEnabled(settings["video"]["vsync"].Bool())
{
	std::ranges::fill(lastFrameTimes, targetFrameTime);
}

std::atomic<FramerateManager::Clock::rep> FramerateManager::lastInputTime{0};

void FramerateManager::noteInput()
{
	lastInputTime = Clock::now().time_since_epoch().count();
}

void FramerateManager::framerateDelay()
{
	Duration timeSpentBusy = Clock::now() - lastTimePoint;

	Duration frameTime = targetFrameTime;
	bool limitFrameRate = !vsyncEnabled;
#ifdef VCMI_MOBILE
	// a few seconds without input: nothing needs a smooth picture, so save battery and heat until the next touch
	static constexpr auto idleAfter = std::chrono::seconds(5);
	static constexpr int idleFrameRate = 30;
	const bool idle = Clock::now() - TimePoint(Duration(lastInputTime.load())) > idleAfter;
	if(idle)
	{
		frameTime = std::max(frameTime, Duration(std::chrono::seconds(1)) / idleFrameRate);
		limitFrameRate = true;
	}

	// TEMPORARY check that the drop works: the rate measured over the last frames, at every switch
	static bool wasIdle = false;
	if(idle != wasIdle)
	{
		logGlobal->info("Idle frame rate %s, measured %d fps before the switch", idle ? "on" : "off", getFramerate());
		wasIdle = idle;
	}
#endif

	if(limitFrameRate && timeSpentBusy < frameTime)
	{
		// if FPS is higher than it should be, then wait some time
		std::this_thread::sleep_for(frameTime - timeSpentBusy);
	}

	// compute actual timeElapsed taking into account actual sleep interval
	// limit it to 100 ms to avoid breaking animation in case of huge lag (e.g. triggered breakpoint)
	TimePoint currentTicks = Clock::now();
	Duration timeElapsed = currentTicks - lastTimePoint;
	if(timeElapsed > std::chrono::milliseconds(100))
		timeElapsed = std::chrono::milliseconds(100);

	lastTimePoint = currentTicks;
	lastFrameIndex = (lastFrameIndex + 1) % lastFrameTimes.size();
	lastFrameTimes[lastFrameIndex] = timeElapsed;
	elapsedSinceConsumed += timeElapsed;
}

ui32 FramerateManager::getElapsedMilliseconds() const
{
	return lastFrameTimes[lastFrameIndex] / std::chrono::milliseconds(1);
}

ui32 FramerateManager::consumeElapsedMilliseconds()
{
	ui32 result = elapsedSinceConsumed / std::chrono::milliseconds(1);
	elapsedSinceConsumed -= std::chrono::milliseconds(result);
	return result;
}

ui32 FramerateManager::getFramerate() const
{
	Duration accumulatedTime = std::accumulate(lastFrameTimes.begin(), lastFrameTimes.end(), Duration());

	auto actualFrameTime = accumulatedTime / lastFrameTimes.size();
	if(actualFrameTime == actualFrameTime.zero())
		return 0;

	return std::round(std::chrono::duration<double>(1) / actualFrameTime);
};
