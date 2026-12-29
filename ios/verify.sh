#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

if ! command -v xcodebuild >/dev/null; then
    echo "Use a Mac with Xcode 16 or later and an iOS 17 or later simulator." >&2
    exit 1
fi

output="$PWD/build"
derived="$output/DerivedData"
mkdir -p "$output"
project=(-project LumaTV.xcodeproj -scheme LumaTV -derivedDataPath "$derived")

build_app() {
    local platform="$1" sdk="$2" name="$3"
    shift 3
    xcodebuild "${project[@]}" -configuration Release -destination "generic/platform=$platform" "$@" build
    local app="$derived/Build/Products/Release-$sdk/LumaTV.app"
    for resource in LumaTV Info.plist Assets.car Sample.mp4; do
        if [[ ! -s "$app/$resource" ]]; then
            echo "Missing $resource in $app" >&2
            exit 1
        fi
    done
    ditto -c -k --keepParent "$app" "$output/LumaTV-$name.zip"
}

select_iphone() {
    xcrun simctl list devices available --json | python3 -c '
import json, re, sys
sdk_major = int(sys.argv[1].split(".")[0])
phones = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    version = re.search(r"\.iOS-(\d+)-(\d+)", runtime)
    if version and 17 <= int(version[1]) <= sdk_major:
        for device in devices:
            if "iPhone" in device.get("deviceTypeIdentifier", device["name"]):
                phones.append((int(version[1]), int(version[2]), device["name"].endswith(" Pro"),
                               device["name"], device["udid"]))
if not phones:
    sys.exit("Install an iOS 17 or later iPhone Simulator runtime in Xcode Settings.")
print(max(phones)[-1])
' "$(xcrun --sdk iphonesimulator --show-sdk-version)"
}

test_app() {
    local phone run result status=0
    phone="$(select_iphone)"
    run="LumaTV-$(date +%Y%m%d-%H%M%S)-$$"
    result="$output/$run.xcresult"
    xcodebuild "${project[@]}" -configuration Debug \
        -destination "platform=iOS Simulator,id=$phone" \
        -parallel-testing-enabled NO -resultBundlePath "$result" test || status=$?
    # Keep XCTest evidence even when a UI assertion failed.
    if [[ -d "$result" ]]; then
        mkdir -p "$output/screenshots"
        xcrun xcresulttool export attachments --path "$result" --output-path "$output/screenshots/$run" \
            || echo "Open $result in Xcode to view test attachments." >&2
    fi
    return "$status"
}

case "${1:-all}" in
    build|all)
        build_app "iOS" iphoneos unsigned-device CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO
        build_app "iOS Simulator" iphonesimulator simulator
        if [[ "${1:-all}" == all ]]; then test_app; fi
        ;;
    test) test_app ;;
    *) echo "Usage: $0 [build|test|all]" >&2; exit 2 ;;
esac
