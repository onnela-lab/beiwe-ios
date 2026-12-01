#!/bin/bash
# Builds Beiwe2 (Debug2) + BeiweUITests and runs the survey UI tests on one simulator, then prints counts.
#
# usage: tests/ui/run_ui_tests.sh SIMULATOR_UDID [-only-testing:BeiweUITests/SurveyUITests/testX ...]
#   env: DERIVED_DATA (default build/dd-uitests), KEEP_SIM=1 keeps a simulator this script booted.
# The app under test replaces its own database with a seeded study (UITEST_SEEDING, Debug2 only), so use a
# simulator whose Beiwe2 install holds nothing you need.
set -u
cd "$(dirname "$0")/../.." || exit 1
ROOT=$(pwd)
UDID=${1:?usage: $0 SIMULATOR_UDID [xcodebuild test args..]}
shift
DD=${DERIVED_DATA:-$ROOT/build/dd-uitests}
BUNDLE_ID=harvard.lab.onnela.beiwe.ios
LOG_DIR=$DD/logs
mkdir -p "$LOG_DIR"
STAMP=$(date +%Y%m%d-%H%M%S)
BUILD_LOG=$LOG_DIR/build-$STAMP.log
TEST_LOG=$LOG_DIR/test-$STAMP.log
RESULT=$LOG_DIR/result-$STAMP.xcresult
DEST="platform=iOS Simulator,id=$UDID"
COMMON=(-workspace Beiwe.xcworkspace -scheme Beiwe2 -configuration Debug2 -derivedDataPath "$DD" -destination "$DEST")

booted_here=0
if ! xcrun simctl list devices | grep -q "$UDID) (Booted)"; then
    echo "booting $UDID"
    xcrun simctl boot "$UDID" || exit 1
    booted_here=1
fi
xcrun simctl bootstatus "$UDID" -b >/dev/null || exit 1

echo "building (log: $BUILD_LOG)"
if ! xcodebuild "${COMMON[@]}" build-for-testing >"$BUILD_LOG" 2>&1; then
    grep -E "error:" "$BUILD_LOG" | head -5
    echo "BUILD FAILED, see $BUILD_LOG"
    exit 1
fi

# location is requested at every study start (GPSManager.startGps); grant it so no alert covers the UI
APP=$DD/Build/Products/Debug2-iphonesimulator/Beiwe2.app
# microphone: the audio survey screen asks on open
xcrun simctl install "$UDID" "$APP" && xcrun simctl privacy "$UDID" grant location-always "$BUNDLE_ID" \
    && xcrun simctl privacy "$UDID" grant microphone "$BUNDLE_ID"

echo "testing (log: $TEST_LOG)"
# progress lines to stdout so a watchdog sees activity; full output in the log.
# diagnostics collection after a failure sat silent > 60 s, so it is off
xcodebuild "${COMMON[@]}" test-without-building -parallel-testing-enabled NO -collect-test-diagnostics never \
    -resultBundlePath "$RESULT" "$@" 2>&1 \
    | tee "$TEST_LOG" | grep --line-buffered -E "^Test Case|^ +t = "
rc=${PIPESTATUS[0]}

passed=$(grep -cE "^Test Case '.*' passed" "$TEST_LOG")
failed=$(grep -cE "^Test Case '.*' failed" "$TEST_LOG")
skipped=$(grep -cE "^Test Case '.*' skipped" "$TEST_LOG")
echo "UI tests: $passed passed, $failed failed, $skipped skipped (rc $rc)"
grep -E "^Test Case '.*' failed|error: -\[" "$TEST_LOG" | cut -c1-300 | head -40
[ "$passed$failed$skipped" = "000" ] && tail -15 "$TEST_LOG"
echo "log: $TEST_LOG  result: $RESULT"

if [ $booted_here = 1 ] && [ "${KEEP_SIM:-0}" != 1 ]; then
    xcrun simctl shutdown "$UDID"
fi
exit $rc
