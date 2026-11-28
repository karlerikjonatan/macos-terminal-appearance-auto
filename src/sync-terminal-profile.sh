#!/bin/bash
# Switches Terminal.app to the profile matching the current system appearance.
# Only touches Terminal if it is already running, so it never launches Terminal
# on an appearance change.
#
# Profile names come from the installed config file written by install.sh.
# Exit 3 means Terminal was closed; the observer must not cache that as a sync.

CONFIG="$HOME/Library/Application Support/macos-terminal-appearance-auto/config"
if [ -f "$CONFIG" ]; then
    # shellcheck source=/dev/null
    source "$CONFIG"
fi

: "${DARK_PROFILE:?DARK_PROFILE not set (missing config?)}"
: "${LIGHT_PROFILE:?LIGHT_PROFILE not set (missing config?)}"

if [ "$#" -eq 0 ]; then
    STYLE="$(defaults read -g AppleInterfaceStyle 2>/dev/null)"
elif [ "$#" -eq 1 ] && { [ "$1" = "Dark" ] || [ "$1" = "Light" ]; }; then
    STYLE="$1"
else
    echo "usage: $0 [Dark|Light]" >&2
    exit 2
fi
if [ "$STYLE" = "Dark" ]; then
    PROFILE="$DARK_PROFILE"
else
    PROFILE="$LIGHT_PROFILE"
fi

echo "$(date '+%Y-%m-%d %H:%M:%S.%3N') sync: appearance='$STYLE' -> profile='$PROFILE'"

OUT="$(/usr/bin/osascript <<EOF 2>&1
tell application "System Events"
    set isRunning to (exists (processes whose name is "Terminal"))
end tell
if isRunning then
    tell application "Terminal"
        set default settings to settings set "$PROFILE"
        repeat with w in windows
            repeat with t in tabs of w
                set current settings of t to settings set "$PROFILE"
            end repeat
        end repeat
    end tell
    return "synced"
else
    return "deferred"
end if
EOF
)"
STATUS=$?
if [ "$STATUS" -eq 0 ] && [ "$OUT" = "deferred" ]; then
    echo "$(date '+%Y-%m-%d %H:%M:%S.%3N') Terminal is not running; sync deferred"
    exit 3
fi
if [ "$OUT" != "synced" ] || [ "$STATUS" -ne 0 ]; then
    echo "$(date '+%Y-%m-%d %H:%M:%S.%3N') osascript exit=$STATUS output: $OUT"
fi
exit "$STATUS"
