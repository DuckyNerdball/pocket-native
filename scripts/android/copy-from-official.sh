#!/system/bin/sh
# Copies the games, saves, built game code and settings of the official
# Pocket Native app into "Pocket Native (test)", so the test app shows the
# same games without building them again.
#
# Run as root: Settings > Thor Settings > Run script as Root, at the bottom.
# It only reads from the official app and only writes into the test app.
# Nothing is deleted. Open "Pocket Native (test)" once before running this.
#
# Everything it does and every error goes to a log in the Download folder:
#   Download/pocket-native-copy-log.txt
# Open it from a file manager's own view of the storage (Files > the
# handheld's name > Download), not from the "Downloads" shortcut.

SRC=io.github.pocketnative
DST=io.github.pocketnative.test
# the log goes through the shared storage's own door, /sdcard, so that file
# managers list it at once: a file put in behind it shows only after a scan.
# where that door is shut to this script, behind it, then in /data/local/tmp
LOG=
for place in /sdcard/Download /storage/emulated/0/Download /data/media/0/Download /data/local/tmp; do
    mkdir -p "$place" 2>/dev/null
    if : 2>/dev/null >"$place/pocket-native-copy-log.txt"; then
        LOG="$place/pocket-native-copy-log.txt"
        break
    fi
done
if [ -n "$LOG" ]; then
    exec >"$LOG" 2>&1
    chmod 664 "$LOG" 2>/dev/null
fi

say() { echo "[copy] $*"; }

say "version 3, $(date)"
say "this log: $LOG"
say "running as: $(id)"
say "selinux: $(getenforce 2>&1)"
say "device: $(getprop ro.product.model) build $(getprop ro.build.display.id)"

if [ "$(id -u)" != "0" ]; then
    say "FAILED: not root. Use Settings > Thor Settings > Run script as Root"
    exit 1
fi

# the test app's user id, asked three ways: its private folder may be closed
# to this script even as root
uid=$(stat -c %u "/data/data/$DST" 2>/dev/null)
[ -n "$uid" ] || uid=$(stat -c %u "/data/media/0/Android/data/$DST" 2>/dev/null)
[ -n "$uid" ] && [ "$uid" != "0" ] || uid=$(pm list packages -U "$DST" 2>/dev/null | sed -n "s/^package:$DST uid:\([0-9]*\).*/\1/p" | head -1)
[ -n "$uid" ] && [ "$uid" != "0" ] || uid=$(dumpsys package "$DST" 2>/dev/null | sed -n 's/.*userId=\([0-9]*\).*/\1/p' | head -1)
if [ -z "$uid" ] || [ "$uid" = "0" ]; then
    say "FAILED: Pocket Native (test) is not installed, or its user id could not be read"
    say "packages seen: $(pm list packages 2>&1 | grep -i pocketnative | tr '\n' ' ')"
    exit 1
fi
say "the test app runs as uid $uid"

am force-stop "$SRC" 2>/dev/null
am force-stop "$DST" 2>/dev/null

# 1. the games and their saves, on the internal storage and on any card
copied=0
seen=0
for root in /data/media/0 /mnt/media_rw/*; do
    from="$root/Android/data/$SRC/files/games"
    to="$root/Android/data/$DST/files/games"
    say "looking in $from"
    ls -ld "$root/Android/data/$SRC" "$from" 2>&1
    [ -d "$from" ] || continue
    ls -la "$from" 2>&1
    mkdir -p "$to" || say "could not make $to"
    for game in "$from"/*; do
        [ -d "$game" ] || continue
        name=$(basename "$game")
        seen=$((seen + 1))
        if [ ! -f "$game/game.3ds" ]; then
            say "skipped $name: no game.3ds in it"
            continue
        fi
        if [ -e "$to/$name/game.3ds" ]; then
            say "kept what the test app already has: $name"
            continue
        fi
        say "copying game $name (large, this can take minutes)"
        if cp -R "$game" "$to/"; then
            copied=$((copied + 1))
        else
            say "FAILED copying $name"
        fi
    done
    # the test app's own folder, owned as Android expects: the app's user id
    # and the shared-storage group, folders passing the group on
    chown -R "$uid:1078" "$root/Android/data/$DST" 2>&1
    chmod -R ug+rwX "$root/Android/data/$DST" 2>&1
    find "$root/Android/data/$DST" -type d -exec chmod g+s {} + 2>/dev/null
    restorecon -R "$root/Android/data/$DST" 2>&1
    say "the test app's games folder now:"
    ls -la "$to" 2>&1
done
say "$seen game folders found, $copied copied"

# 2. the code built on the device, the console keys and the settings. these
# are in the apps' private folders, which some firmware closes even to root:
# without them the games still show, and Build games builds them again from
# their own copies
private=0
if [ -d "/data/data/$SRC/files" ] && [ -d "/data/data/$DST" ]; then
    mkdir -p "/data/data/$DST/files"
    for part in code config aes_keys.txt; do
        from="/data/data/$SRC/files/$part"
        to="/data/data/$DST/files/$part"
        [ -e "$from" ] || { say "the official app has no $part"; continue; }
        if [ -d "$from" ]; then
            mkdir -p "$to" && cp -R "$from/." "$to/" && private=$((private + 1)) && say "copied $part" || say "FAILED copying $part"
        else
            cp "$from" "$to" && private=$((private + 1)) && say "copied $part" || say "FAILED copying $part"
        fi
    done
    gid=$(stat -c %g "/data/data/$DST")
    chown -R "$uid:$gid" "/data/data/$DST/files" 2>&1
    restorecon -RF "/data/data/$DST/files" 2>&1
    ls -la "/data/data/$DST/files" "/data/data/$DST/files/code" 2>&1
else
    say "the apps' private folders are closed to this script:"
    ls -ld "/data/data/$SRC" "/data/data/$SRC/files" "/data/data/$DST" 2>&1
fi

# a copy of this log where the test app can read it too
if [ -n "$LOG" ] && [ -d "/data/media/0/Android/data/$DST/files" ]; then
    cp "$LOG" "/data/media/0/Android/data/$DST/files/copy-log.txt" 2>/dev/null
    chown "$uid:1078" "/data/media/0/Android/data/$DST/files/copy-log.txt" 2>/dev/null
fi

if [ "$copied" -gt 0 ] && [ "$private" -eq 0 ]; then
    say "RESULT: games and saves copied, built code not. In the test app: Build games > the games built already > build them"
elif [ "$copied" -gt 0 ]; then
    say "RESULT: done. Open Pocket Native (test): the games are in the list"
elif [ "$seen" -gt 0 ]; then
    say "RESULT: nothing new copied, see the lines above"
else
    say "RESULT: no games of the official app were found"
fi
