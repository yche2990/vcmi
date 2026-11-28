#!/usr/bin/env bash

scriptDir=$(dirname "${BASH_SOURCE[0]}")

. "$scriptDir/macos-common.sh"

echo "Installed Xcode versions:"
for app in /Applications/Xcode*.app; do echo "  $app"; done

# Apps must be built with the iOS 27 SDK to use the whole display of devices
# introduced with it (e.g. iPhone Duo) instead of running in compatibility mode
xcodeApp=""
for app in /Applications/Xcode_27*.app; do
	[ -d "$app" ] && xcodeApp="$app"
done
if [ -z "$xcodeApp" ]; then
	# the xcode-27 runner image may have it only as the default Xcode
	if xcodebuild -version | grep -q '^Xcode 27'; then
		xcodeApp=$(xcode-select -p | sed 's#/Contents/Developer$##')
	else
		echo "Xcode 27 not found"
		exit 1
	fi
fi
echo "Using $xcodeApp"
echo DEVELOPER_DIR="$xcodeApp" >> $GITHUB_ENV
