#!/bin/zsh

if [[ ${CI:-} == "true" ]]; then exit 0; fi

# Xcode 27 no longer allows installing to devices before iOS 17
# so you can use this script to install to those devices instead.
# - Install airdrop-cli on mac (brew install --HEAD vldmrkl/formulae/airdrop-cli)
# - Install trollstore on iPhone/iPad (https://ios.cfw.guide/installing-trollstore/)
# - Build with Xcode
# - Run this script

APP=`find ~/Library/Developer/Xcode/DerivedData \
-name "VoiceMode.app" \
-path "*Products/Debug-iphoneos/*" \
-not -path "*.noindex/*" \
-print -quit`

echo "Using: $APP"
mkdir Payload
cp -R "$APP" Payload/
zip -r VoiceMode.ipa Payload
rm -rf Payload
airdrop VoiceMode.ipa
rm VoiceMode.ipa
