#!/usr/bin/env bash
set -eu

adb shell settings put secure show_ime_with_hard_keyboard 1
reports=android/app/build/reports/emulator-screenshots
mkdir -p "$reports"
capture_keyboard_fixture() {
    adb pull /sdcard/Android/data/dev.zedlink.app/files/terminal-keyboard-fixture.png "$reports/" || true
}
trap capture_keyboard_fixture EXIT
gradle -p android --no-daemon connectedDebugAndroidTest
