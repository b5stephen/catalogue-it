#!/bin/zsh
# Xcode Cloud runs this before every xcodebuild action. A Mac app signed for development with
# iCloud or push entitlements launches only on Macs its profile names, and Xcode Cloud's runners
# aren't among them, so the macOS UI-test build drops those keys. The tests run with
# --ui-testing (in-memory store, CloudKit off), so they don't need them. Archives keep them.
set -eu

[[ "${CI_XCODEBUILD_ACTION:-}" == "build-for-testing" && "${CI_PRODUCT_PLATFORM:-}" == "macOS" ]] || exit 0

entitlements="$CI_PRIMARY_REPOSITORY_PATH/catalogue-it/catalogue-it-macOS.entitlements"
for key in \
    com.apple.developer.aps-environment \
    com.apple.developer.icloud-container-identifiers \
    com.apple.developer.icloud-services \
    com.apple.developer.ubiquity-kvstore-identifier
do
    /usr/libexec/PlistBuddy -c "Delete :$key" "$entitlements" 2>/dev/null || true
done
echo "Removed iCloud and push entitlements for the macOS test build:"
cat "$entitlements"
