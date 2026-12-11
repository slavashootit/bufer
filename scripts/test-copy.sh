#!/bin/bash
# A throwaway copy of Bufer for checks: bundle id com.slava.bufer.test, its own settings and its own
# data folder, so the real Bufer, its history and its settings are never touched.
#   scripts/test-copy.sh start [data-folder-to-copy]   build and launch (optionally on a copy of a history)
#   scripts/test-copy.sh cmd <command>                 send a test command (see TestHooks)
#   scripts/test-copy.sh shot <name>                   capture the copy's windows to $WORK/shots
#   scripts/test-copy.sh stop                          quit and remove everything it made
set -euo pipefail
cd "$(dirname "$0")/.."
WORK="${BUFER_TEST_WORK:-${TMPDIR:-/tmp}/bufer-test-copy}"
APP="$WORK/Bufer Test.app"
DOMAIN=com.slava.bufer.test

pid() { pgrep -f "$APP/Contents/MacOS/Bufer" || true; }

case "${1:-}" in
start)
    mkdir -p "$WORK/data" "$WORK/shots"
    if [ -n "${2:-}" ]; then
        sqlite3 "file:$2/history.sqlite?mode=ro" ".backup '$WORK/data/history.sqlite'"
        # APFS clones: no extra disk space.
        [ -d "$2/images" ] && cp -cR "$2/images" "$WORK/data/images"
    fi
    swift build -c release --product Bufer -Xswiftc -DBUFER_TEST >/dev/null
    rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
    cp "$(swift build -c release --show-bin-path)/Bufer" "$APP/Contents/MacOS/Bufer"
    cp Info.plist "$APP/Contents/Info.plist"
    [ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $DOMAIN" -c "Set :CFBundleDisplayName Bufer Test" \
        -c "Set :CFBundleName Bufer Test" "$APP/Contents/Info.plist"
    codesign --force --sign - "$APP" 2>/dev/null
    # Shortcuts that do not clash with the real Bufer: ⌃⌥V and ⌃⌥⇧V.
    defaults write $DOMAIN showShortcut -dict code -int 9 mods -int 6144
    defaults write $DOMAIN plainShortcut -dict code -int 9 mods -int 6656
    defaults write $DOMAIN queueShortcut -dict code -int 9 mods -int 4352
    defaults write $DOMAIN showStatusIcon -bool YES
    BUFER_HOME="$WORK/data" "$APP/Contents/MacOS/Bufer" >/dev/null 2>&1 &
    sleep 2; echo "pid $(pid)"
    ;;
cmd)
    swift -e 'import Foundation; DistributedNotificationCenter.default().postNotificationName(.init("com.slava.bufer.test.cmd"), object: CommandLine.arguments[1], userInfo: nil, deliverImmediately: true)' "$2" 2>/dev/null \
      || { echo "Не вдалося надіслати команду" >&2; exit 1; }
    ;;
shot)
    P=$(pid); [ -n "$P" ] || { echo "Тестова копія не запущена: спершу scripts/test-copy.sh start" >&2; exit 1; }
    swift -e '
import AppKit
let pid = Int32(CommandLine.arguments[1])!
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
var n = 0
for w in list where (w[kCGWindowOwnerPID as String] as? Int32) == pid {
    let b = w[kCGWindowBounds as String] as! [String: Any]
    guard (b["Height"] as! Double) > 40 else { continue }
    let p = Process(); p.launchPath = "/usr/sbin/screencapture"
    p.arguments = ["-x", "-o", "-l", "\(w[kCGWindowNumber as String] as! Int)", "\(CommandLine.arguments[2])-\(n).png"]
    p.launch(); p.waitUntilExit(); n += 1
}' "$P" "$WORK/shots/$2"
    ls "$WORK/shots/$2"-*.png 2>/dev/null || echo "Немає видимих вікон"
    ;;
stop)
    P=$(pid); [ -n "$P" ] && kill "$P" && sleep 1
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$APP" 2>/dev/null || true
    defaults delete $DOMAIN 2>/dev/null || true
    rm -f ~/Library/Preferences/$DOMAIN.plist
    rm -rf "$WORK" ~/Library/Caches/$DOMAIN ~/Library/HTTPStorages/$DOMAIN "$HOME/Library/Saved Application State/$DOMAIN.savedState"
    echo "Тестову копію й усі її дані видалено"
    ;;
*)
    echo "Як: scripts/test-copy.sh start [тека-даних] | cmd <команда> | shot <назва> | stop" >&2; exit 1 ;;
esac
