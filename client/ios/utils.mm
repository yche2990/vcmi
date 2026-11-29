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

#include "../../lib/VCMIDirs.h"

#include <mach/mach.h>
#include <os/proc.h>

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

void startMemoryLogging()
{
	std::thread([]()
	{
		const auto path = VCMIDirs::get().userLogsPath() / "VCMI_Memory_log.txt";
		FILE * file = std::fopen(path.string().c_str(), "w");
		if(!file)
			return;

		size_t loggedFootprint = 0;
		for(;;)
		{
			task_vm_info_data_t info;
			mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
			const size_t footprint = task_info(mach_task_self(), TASK_VM_INFO, reinterpret_cast<task_info_t>(&info), &count) == KERN_SUCCESS ? info.phys_footprint : 0;
			const size_t available = os_proc_available_memory();

			// a line per change of 16 MB or more, so that the file shows the trend without growing much
			constexpr size_t step = 16 * 1024 * 1024;
			if(footprint > loggedFootprint + step || footprint + step < loggedFootprint)
			{
				const auto now = std::chrono::system_clock::to_time_t(std::chrono::system_clock::now());
				char timeText[32];
				std::strftime(timeText, sizeof(timeText), "%H:%M:%S", std::localtime(&now));
				std::fprintf(file, "%s used %zu MB, still allowed %zu MB\n", timeText, footprint >> 20, available >> 20);
				std::fflush(file); // the system may end the app at any moment
				loggedFootprint = footprint;
			}
			std::this_thread::sleep_for(std::chrono::milliseconds(500));
		}
	}).detach();
}
}
