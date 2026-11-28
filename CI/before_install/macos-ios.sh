#!/usr/bin/env bash

scriptDir=$(dirname "${BASH_SOURCE[0]}")

. "$scriptDir/macos-common.sh"

# Apps must be built with the iOS 27 SDK to use the whole display of devices
# introduced with it (e.g. iPhone Duo) instead of running in compatibility mode
xcodeApp=$(ls -d /Applications/Xcode_27*.app 2>/dev/null | sort -V | tail -n 1)
if [ -z "$xcodeApp" ]; then
	echo "Xcode 27 not found, available:"
	ls -d /Applications/Xcode*.app
	exit 1
fi
echo "Using $xcodeApp"
echo DEVELOPER_DIR="$xcodeApp" >> $GITHUB_ENV
