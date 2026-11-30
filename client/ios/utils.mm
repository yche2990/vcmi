/*
 * utils.mm, part of VCMI engine
 *
 * Authors: listed in file AUTHORS in main folder
 *
 * License: GNU General Public License v2.0 or later
 * Full text of license available in license.txt file, in main folder
 *
 */

#include "StdInc.h"
#include "utils.h"
#include "iOS_utils.h"

#import <UIKit/UIKit.h>
#import <BackgroundTasks/BackgroundTasks.h>
#import <UserNotifications/UserNotifications.h>

#include "../../lib/VCMIDirs.h"
#include "../../lib/CConfigHandler.h"

#include <mach/mach.h>
#include <os/proc.h>
#include <malloc/malloc.h>

namespace
{
UIActivityIndicatorView *indicator;
}

namespace iOS_utils
{
double screenScale()
{
	UIWindowScene *scene = iOS_utils::applicationWindowScene();
	if (scene)
		return scene.screen.nativeScale;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
	return UIScreen.mainScreen.nativeScale;
#pragma clang diagnostic pop
}

void showLoadingIndicator()
{
	NSCAssert(!indicator, @"activity indicator must be hidden before attempting to show it again");
	indicator = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
	indicator.color = UIColor.whiteColor;
	[indicator startAnimating];

	UIView *mainView = iOS_utils::rootViewController().view;
	if (!mainView)
	{
		indicator = nil;
		return;
	}
	indicator.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
	mainView.userInteractionEnabled = NO;
	[mainView addSubview:indicator];
	indicator.center = {CGRectGetMidX(mainView.bounds), CGRectGetMidY(mainView.bounds)};
}

void hideLoadingIndicator()
{
	indicator.superview.userInteractionEnabled = YES;
	[indicator stopAnimating];
	[indicator removeFromSuperview];
	indicator = nil;
}

void hapticFeedback()
{
    auto hapticGen = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [hapticGen impactOccurred];
}

namespace
{
std::mutex memoryLogMutex;
FILE * memoryLogFile = nullptr;

size_t currentFootprint()
{
	task_vm_info_data_t info;
	mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
	return task_info(mach_task_self(), TASK_VM_INFO, reinterpret_cast<task_info_t>(&info), &count) == KERN_SUCCESS ? info.phys_footprint : 0;
}

/// One line: total used, of it the heap (game data, decoded images) - the rest is mostly textures and code
void writeMemoryLine(const char * stage)
{
	malloc_statistics_t heap{};
	malloc_zone_statistics(nullptr, &heap);

	const auto now = std::chrono::system_clock::to_time_t(std::chrono::system_clock::now());
	char timeText[32];
	std::strftime(timeText, sizeof(timeText), "%H:%M:%S", std::localtime(&now));

	std::lock_guard lock(memoryLogMutex);
	if(!memoryLogFile)
		return;
	std::fprintf(memoryLogFile, "%s used %zu MB (heap %zu MB, other %zu MB), still allowed %zu MB%s%s\n",
		timeText, currentFootprint() >> 20, heap.size_in_use >> 20,
		currentFootprint() > heap.size_in_use ? (currentFootprint() - heap.size_in_use) >> 20 : 0,
		os_proc_available_memory() >> 20, stage ? " <- " : "", stage ? stage : "");
	std::fflush(memoryLogFile); // the system may end the app at any moment
}

// TEMPORARY memory check: what the memory outside of the heap is made of
void writeMemoryBreakdown()
{
	size_t mallocRegions = 0, gpu = 0, images = 0, stacks = 0, anonymous = 0, rest = 0;
	vm_address_t address = 0;
	natural_t depth = 0;
	for(;;)
	{
		vm_size_t size = 0;
		vm_region_submap_info_data_64_t info{};
		mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
		if(vm_region_recurse_64(mach_task_self(), &address, &size, &depth, reinterpret_cast<vm_region_recurse_info_t>(&info), &count) != KERN_SUCCESS)
			break;
		if(info.is_submap)
		{
			++depth;
			continue;
		}
		const size_t bytes = static_cast<size_t>(info.pages_dirtied + info.pages_swapped_out) * vm_page_size;
		switch(info.user_tag)
		{
			case VM_MEMORY_MALLOC: case VM_MEMORY_MALLOC_SMALL: case VM_MEMORY_MALLOC_LARGE: case VM_MEMORY_MALLOC_LARGE_REUSABLE:
			case VM_MEMORY_MALLOC_LARGE_REUSED: case VM_MEMORY_MALLOC_HUGE: case VM_MEMORY_MALLOC_TINY: case VM_MEMORY_MALLOC_NANO:
			case VM_MEMORY_MALLOC_MEDIUM:
				mallocRegions += bytes; break;
			case VM_MEMORY_IOKIT: case VM_MEMORY_IOACCELERATOR: case VM_MEMORY_IOSURFACE:
				gpu += bytes; break;
			case VM_MEMORY_CGIMAGE: case VM_MEMORY_COREGRAPHICS: case VM_MEMORY_COREGRAPHICS_DATA: case VM_MEMORY_COREGRAPHICS_SHARED:
			case VM_MEMORY_COREGRAPHICS_FRAMEBUFFERS: case VM_MEMORY_COREGRAPHICS_BACKINGSTORES: case VM_MEMORY_IMAGEIO: case VM_MEMORY_LAYERKIT:
				images += bytes; break;
			case VM_MEMORY_STACK:
				stacks += bytes; break;
			case 0:
				anonymous += bytes; break;
			default:
				rest += bytes; break;
		}
		address += size;
	}

	malloc_statistics_t heap{};
	malloc_zone_statistics(nullptr, &heap);

	std::lock_guard lock(memoryLogMutex);
	if(!memoryLogFile)
		return;
	std::fprintf(memoryLogFile, "         heap pages %zu MB (in use %zu MB), gpu %zu MB, system images %zu MB, stacks %zu MB, untagged %zu MB, rest %zu MB\n",
		mallocRegions >> 20, heap.size_in_use >> 20, gpu >> 20, images >> 20, stacks >> 20, anonymous >> 20, rest >> 20);
	std::fflush(memoryLogFile);
}
}

void logMemoryStage(const std::string & stage)
{
	writeMemoryLine(stage.c_str());
	writeMemoryBreakdown();
}

void startMemoryLogging()
{
	const auto path = VCMIDirs::get().userLogsPath() / "VCMI_Memory_log.txt";
	{
		std::lock_guard lock(memoryLogMutex);
		memoryLogFile = std::fopen(path.string().c_str(), "w");
		if(!memoryLogFile)
			return;
	}

	std::thread([]()
	{
		size_t loggedFootprint = 0;
		for(;;)
		{
			const size_t footprint = currentFootprint();

			// a line per change of 16 MB or more, so that the file shows the trend without growing much
			constexpr size_t step = 16 * 1024 * 1024;
			if(footprint > loggedFootprint + step || footprint + step < loggedFootprint)
			{
				writeMemoryLine(nullptr);
				loggedFootprint = footprint;
			}
			std::this_thread::sleep_for(std::chrono::milliseconds(500));
		}
	}).detach();
}
}

namespace
{
NSObject * backgroundTurnsLock = [NSObject new];
bool backgroundTurnsRegistered = false;
bool backgroundTurnsWanted = false;
int64_t backgroundTurnsTotal = 0;
int64_t backgroundTurnsDone = 0;
NSString * backgroundTurnsSubtitle = @"";
BGTask * backgroundTurnsTask = nil; // a BGContinuedProcessingTask
/// how far into the current turn the progress shows, out of backgroundTurnUnits
int64_t backgroundTurnsWithinTurn = 0;
/// units added to the total once a long turn has used up its share, so the progress never stands still
int64_t backgroundTurnsExtraUnits = 0;
constexpr int64_t backgroundTurnUnits = 100;
dispatch_source_t backgroundTurnsTicker = nil;
bool backgroundJobOwned = false; // the task was begun for an automatic battle

NSString * toNSString(const std::string & text)
{
	return [NSString stringWithUTF8String:text.c_str()] ?: @"";
}

/// Must be covered by BGTaskSchedulerPermittedIdentifiers ("<bundle id at build time>.*") and start
/// with the bundle id - which sideloading may extend, so it is taken at run time
NSString * backgroundTurnsIdentifier()
{
	return [NSBundle.mainBundle.bundleIdentifier stringByAppendingString:@".turns"];
}

API_AVAILABLE(ios(26.0)) void applyBackgroundTurnsProgress(BGContinuedProcessingTask * task)
{
	task.progress.totalUnitCount = std::max<int64_t>(backgroundTurnsTotal, 1) * backgroundTurnUnits + backgroundTurnsExtraUnits;
	task.progress.completedUnitCount = std::min(backgroundTurnsDone * backgroundTurnUnits + backgroundTurnsWithinTurn, task.progress.totalUnitCount);
	[task updateTitle:task.title subtitle:backgroundTurnsSubtitle];
}

/// iOS ends a continued task whose progress stands still, and one AI turn can take minutes - so
/// within a turn the progress keeps creeping forward, ever slower, without reaching the next turn
API_AVAILABLE(ios(26.0)) void startBackgroundTurnsTicker()
{
	if(backgroundTurnsTicker)
		return;

	backgroundTurnsTicker = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
	dispatch_source_set_timer(backgroundTurnsTicker, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), 2 * NSEC_PER_SEC, NSEC_PER_SEC / 2);
	dispatch_source_set_event_handler(backgroundTurnsTicker, ^{
		@synchronized(backgroundTurnsLock)
		{
			if(!backgroundTurnsTask)
				return;
			const int64_t ceiling = backgroundTurnUnits - 5;
			if(backgroundTurnsWithinTurn < ceiling)
				backgroundTurnsWithinTurn += std::max<int64_t>(1, (ceiling - backgroundTurnsWithinTurn) / 12);
			else
			{
				// iOS ended the task once the progress had stood at the ceiling for half a minute
				backgroundTurnsWithinTurn += 1;
				backgroundTurnsExtraUnits += 1;
			}
			applyBackgroundTurnsProgress(((BGContinuedProcessingTask *)backgroundTurnsTask));
		}
	});
	dispatch_resume(backgroundTurnsTicker);
}

/// call with backgroundTurnsLock held
void stopBackgroundTurnsTicker()
{
	if(!backgroundTurnsTicker)
		return;
	dispatch_source_cancel(backgroundTurnsTicker);
	backgroundTurnsTicker = nil;
}

API_AVAILABLE(ios(26.0)) bool registerBackgroundTurns()
{
	if(backgroundTurnsRegistered)
		return true;

	@try
	{
		backgroundTurnsRegistered = [BGTaskScheduler.sharedScheduler registerForTaskWithIdentifier:backgroundTurnsIdentifier() usingQueue:nil launchHandler:^(BGTask * task)
		{
			auto * continued = ((BGContinuedProcessingTask *)task);
			bool finishNow = false;
			@synchronized(backgroundTurnsLock)
			{
				if(backgroundTurnsWanted)
				{
					backgroundTurnsTask = continued;
					applyBackgroundTurnsProgress(continued);
					startBackgroundTurnsTicker();
				}
				else
					finishNow = true;
			}
			if(finishNow)
			{
				[continued setTaskCompletedWithSuccess:YES];
				return;
			}

			__weak BGContinuedProcessingTask * weakTask = continued;
			continued.expirationHandler = ^{
				BGContinuedProcessingTask * expired = weakTask;
				@synchronized(backgroundTurnsLock)
				{
					if(expired && backgroundTurnsTask == expired)
					{
						backgroundTurnsTask = nil;
						stopBackgroundTurnsTicker();
					}
				}
				logGlobal->info("iOS stopped running the other players' turns in the background");
				[expired setTaskCompletedWithSuccess:NO];
			};
		}];
	}
	@catch(NSException * exception)
	{
		logGlobal->warn("Cannot register the background turns task: %s", exception.reason.UTF8String ?: "");
		backgroundTurnsRegistered = false;
	}
	return backgroundTurnsRegistered;
}
}

namespace iOS_utils
{
void beginBackgroundTurns(int totalTurns, const std::string & title, const std::string & subtitle)
{
	if(@available(iOS 26.0, *))
	{
		@synchronized(backgroundTurnsLock)
		{
			backgroundTurnsTotal = totalTurns;
			backgroundTurnsDone = 0;
			backgroundTurnsWithinTurn = 0;
			backgroundTurnsExtraUnits = 0;
			backgroundTurnsSubtitle = toNSString(subtitle);

			if(backgroundTurnsWanted)
			{
				if(backgroundTurnsTask)
					applyBackgroundTurnsProgress(((BGContinuedProcessingTask *)backgroundTurnsTask));
				return;
			}

			if(!registerBackgroundTurns())
				return;

			backgroundTurnsWanted = true;
		}

		// asked once, while the app is on screen, so that "your turn" can be shown later
		[UNUserNotificationCenter.currentNotificationCenter requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound) completionHandler:^(BOOL granted, NSError * error) { (void)granted; (void)error; }];

		auto * request = [[BGContinuedProcessingTaskRequest alloc] initWithIdentifier:backgroundTurnsIdentifier() title:toNSString(title) subtitle:toNSString(subtitle)];
		request.strategy = BGContinuedProcessingTaskRequestSubmissionStrategyFail;

		NSError * error = nil;
		if(![BGTaskScheduler.sharedScheduler submitTaskRequest:request error:&error])
		{
			logGlobal->warn("iOS did not accept the background turns task: %s", error.localizedDescription.UTF8String ?: "");
			@synchronized(backgroundTurnsLock)
			{
				backgroundTurnsWanted = false;
			}
			return;
		}
		logGlobal->info("Other players' turns may continue in the background (%d turns)", totalTurns);
	}
}

void updateBackgroundTurns(int finishedTurns, const std::string & subtitle)
{
	if(@available(iOS 26.0, *))
	{
		@synchronized(backgroundTurnsLock)
		{
			// what a long turn ran past its share stays counted, so the progress never goes back
			if(finishedTurns > backgroundTurnsDone)
				backgroundTurnsWithinTurn = std::max<int64_t>(0, backgroundTurnsWithinTurn - (finishedTurns - backgroundTurnsDone) * backgroundTurnUnits);
			else if(finishedTurns != backgroundTurnsDone)
				backgroundTurnsWithinTurn = 0;
			backgroundTurnsDone = finishedTurns;
			backgroundTurnsSubtitle = toNSString(subtitle);
			if(backgroundTurnsTask)
				applyBackgroundTurnsProgress(((BGContinuedProcessingTask *)backgroundTurnsTask));
		}
	}
}

void endBackgroundTurns(const std::string & notificationText, bool appInBackground)
{
	if(@available(iOS 26.0, *))
	{
		BGTask * task = nil;
		bool wasWanted = false;
		@synchronized(backgroundTurnsLock)
		{
			wasWanted = backgroundTurnsWanted;
			backgroundTurnsWanted = false;
			backgroundJobOwned = false;
			task = backgroundTurnsTask;
			backgroundTurnsTask = nil;
			stopBackgroundTurnsTicker();
			if(task)
			{
				auto * continued = ((BGContinuedProcessingTask *)task);
				continued.progress.completedUnitCount = continued.progress.totalUnitCount;
			}
		}
		if(task)
			[task setTaskCompletedWithSuccess:YES];

		if(!wasWanted || notificationText.empty() || !appInBackground)
			return;

		auto * content = [UNMutableNotificationContent new];
		content.title = @"VCMI";
		content.body = toNSString(notificationText);
		content.sound = UNNotificationSound.defaultSound;
		auto * request = [UNNotificationRequest requestWithIdentifier:@"vcmi.yourTurn" content:content trigger:nil];
		[UNUserNotificationCenter.currentNotificationCenter addNotificationRequest:request withCompletionHandler:nil];
	}
}

void beginBackgroundJob(const std::string & title, const std::string & subtitle)
{
	@synchronized(backgroundTurnsLock)
	{
		if(backgroundTurnsWanted)
			return;
	}
	beginBackgroundTurns(1, title, subtitle);
	@synchronized(backgroundTurnsLock)
	{
		backgroundJobOwned = backgroundTurnsWanted;
	}
}

void endBackgroundJob(const std::string & notificationText, bool appInBackground)
{
	@synchronized(backgroundTurnsLock)
	{
		if(!backgroundJobOwned)
			return;
	}
	endBackgroundTurns(notificationText, appInBackground);
}

namespace
{
boost::filesystem::path resumeMarkerPath()
{
	return VCMIDirs::get().userCachePath() / "resume_after_background.txt";
}
}

void rememberResumeSave(const std::string & savePath)
{
	std::ofstream file(resumeMarkerPath().string(), std::ios::trunc);
	file << savePath;
}

void forgetResumeSave()
{
	boost::system::error_code error;
	boost::filesystem::remove(resumeMarkerPath(), error);
}

std::string takeResumeSave()
{
	std::string savePath;
	{
		std::ifstream file(resumeMarkerPath().string());
		std::getline(file, savePath);
	}
	forgetResumeSave();
	return savePath;
}

void holdUntil(std::function<bool()> done, std::function<void()> onDone)
{
	__block UIBackgroundTaskIdentifier task = UIBackgroundTaskInvalid;
	__block bool finished = false;
	auto finish = ^(bool completed)
	{
		if(finished)
			return;
		finished = true;
		if(completed && onDone)
			onDone();
		if(task != UIBackgroundTaskInvalid)
			[UIApplication.sharedApplication endBackgroundTask:task];
		task = UIBackgroundTaskInvalid;
	};
	task = [UIApplication.sharedApplication beginBackgroundTaskWithName:@"VCMI save" expirationHandler:^{
		logGlobal->warn("The system ended the time given for saving");
		finish(false);
	}];

	const auto started = std::chrono::steady_clock::now();
	__block void (^poll)(void);
	auto pollBlock = ^{
		if(finished)
			return;
		if(done())
		{
			logGlobal->info("Save finished %d ms after leaving", static_cast<int>(std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - started).count()));
			finish(true);
			return;
		}
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC), dispatch_get_main_queue(), poll);
	};
	poll = pollBlock;
	dispatch_async(dispatch_get_main_queue(), poll);
}
}
