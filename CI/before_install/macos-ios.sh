#!/usr/bin/env bash

scriptDir=$(dirname "${BASH_SOURCE[0]}")

. "$scriptDir/macos-common.sh"

echo "Installed Xcode versions:"
for app in /Applications/Xcode*.app; do echo "  $app"; done

# Apps must be built with the iOS 27.1 SDK or later to use the whole display of iPhone Duo,
# with older SDKs they keep clear of its status bar and camera strip. Use the newest Xcode 27.
xcodeApp=""
for app in $(ls -d /Applications/Xcode_27*.app 2>/dev/null | sort -V); do
	version=$(defaults read "$app/Contents/Info" CFBundleShortVersionString 2>/dev/null)
	case "$version" in
		27.0*|"") ;;
		27.*) xcodeApp="$app" ;;
	esac
done
if [ -z "$xcodeApp" ]; then
	echo "Xcode 27.1 or later not found"
	exit 1
fi
echo "Using $xcodeApp ($(defaults read "$xcodeApp/Contents/Info" CFBundleShortVersionString))"
echo DEVELOPER_DIR="$xcodeApp" >> $GITHUB_ENV
