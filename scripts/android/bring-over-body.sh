#!/system/bin/sh
# The body of pn-bring-over.sh: copies the games, saves, built game code and
# settings of the official Pocket Native app into "Pocket Native (test)".
# It only reads from the official app and only writes into the test app.
#
# AYN's Run script as Root does not run a file as a script: it hands the file
# to its root service a line at a time, each line a command of its own, with
# no variables kept between them. So pn-bring-over.sh is one short command
# line that writes this body out whole and runs it, and holds this body as
# comment lines, which do nothing when they are handed over one by one.
# inside.sh puts the two together.

SRC=io.github.pocketnative
DST=io.github.pocketnative.test
NAME=pn-bring-over-log.txt

# the log, added to wherever it can be written: through the shared storage's
# own door first, where file managers list it at once
LOG=/data/local/tmp/$NAME
for place in /sdcard/Download /storage/emulated/0/Download /data/media/0/Download; do
    if echo "[copy] the script's body started, $(date)" >>"$place/$NAME" 2>/dev/null; then
        LOG="$place/$NAME"
        break
    fi
done
exec >>"$LOG" 2>&1

say() { echo "[copy] $*"; }

say "---- version 6, $(date)"
say "this log: $LOG"
say "running as: $(id)"
say "selinux: $(getenforce 2>&1)"
say "device: $(getprop ro.product.model) build $(getprop ro.build.display.id)"
# a folder an earlier version of this script left behind by mistake
rmdir /data/data/files 2>/dev/null

# one run at a time: a second one started while the first still copies would
# take half-copied games for whole ones
LOCK=/data/local/tmp/pnbo.lock
if [ -f "$LOCK" ] && kill -0 "$(cat "$LOCK")" 2>/dev/null; then
    say "RESULT: an earlier run (process $(cat "$LOCK")) is still copying. Wait for its RESULT line, do not start it again"
    exit 0
fi
echo $$ >"$LOCK"

if [ "$(id -u)" != "0" ]; then
    say "FAILED: not root. Use Settings > Thor Settings > Run script as Root"
    exit 1
fi

# the test app's user id, asked three ways: its private folder may be closed
# to this script even as root
uid=$(stat -c %u "/data/data/$DST" 2>/dev/null)
[ -n "$uid" ] && [ "$uid" != "0" ] || uid=$(stat -c %u "/data/media/0/Android/data/$DST" 2>/dev/null)
[ -n "$uid" ] && [ "$uid" != "0" ] || uid=$(pm list packages -U "$DST" 2>/dev/null | sed -n "s/^package:$DST uid:\([0-9]*\).*/\1/p" | head -1)
[ -n "$uid" ] && [ "$uid" != "0" ] || uid=$(dumpsys package "$DST" 2>/dev/null | sed -n 's/.*userId=\([0-9]*\).*/\1/p' | head -1)
if [ -z "$uid" ] || [ "$uid" = "0" ]; then
    say "packages seen: $(pm list packages 2>&1 | grep -i pocketnative | tr '\n' ' ')"
    say "RESULT: FAILED. Pocket Native (test) is not installed, or its user id could not be read. Install it, open it once, run this again"
    rm -f "$LOCK"
    exit 0
fi
say "the test app runs as uid $uid"

# neither app may be open: the test app would list half-copied games, the
# official one might be writing a save
am force-stop "$SRC" 2>&1
am force-stop "$DST" 2>&1

# 1. the games and their saves, on the internal storage and on any card
copied=0
kept=0
failed=0
seen=0
for root in /data/media/0 /mnt/media_rw/*; do
    from="$root/Android/data/$SRC/files/games"
    to="$root/Android/data/$DST/files/games"
    say "looking in $from"
    [ -d "$from" ] || { say "none there"; continue; }
    mkdir -p "$to" || { say "could not make $to"; continue; }
    # what an interrupted run left half-copied
    rm -rf "$to"/.part-* 2>/dev/null
    for game in "$from"/*; do
        [ -d "$game" ] || continue
        name=$(basename "$game")
        if [ ! -f "$game/game.3ds" ]; then
            say "skipped $name: no game.3ds in it"
            continue
        fi
        seen=$((seen + 1))
        if [ -e "$to/$name/game.3ds" ]; then
            # whole only if its game is as long as the official app's
            if [ "$(stat -c %s "$to/$name/game.3ds")" = "$(stat -c %s "$game/game.3ds")" ]; then
                kept=$((kept + 1))
                say "kept what the test app already has: $name"
                continue
            fi
            say "$name in the test app is cut short, copying it again"
            rm -rf "$to/$name"
        fi
        need=$(du -sk "$game" 2>/dev/null | cut -f1)
        free=$(df -k "$to" 2>/dev/null | tail -1 | awk '{ print $4 }')
        if [ -n "$need" ] && [ -n "$free" ] && [ "$free" -lt "$((need + 524288))" ]; then
            failed=$((failed + 1))
            say "FAILED $name: needs $((need / 1024)) MiB, only $((free / 1024)) MiB free"
            continue
        fi
        say "copying game $name, $((need / 1024)) MiB"
        # under another name until it is whole, so nothing takes a half for a game
        if cp -R "$game" "$to/.part-$name" && mv "$to/.part-$name" "$to/$name"; then
            copied=$((copied + 1))
        else
            failed=$((failed + 1))
            say "FAILED copying $name"
            rm -rf "$to/.part-$name"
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
say "$seen games found: $copied copied, $kept there already, $failed failed"

# 2. the code built on the device, the console keys and the settings, in the
# apps' private folders. without the code a game still shows but runs at
# half speed, every instruction worked out as it goes
private=0
code=0
PRIV=
for place in /data/data /data/user/0; do
    [ -d "$place/$SRC/files" ] && [ -d "$place/$DST" ] && { PRIV=$place; break; }
done
if [ -n "$PRIV" ]; then
    say "the official app's private files, in $PRIV:"
    ls -la "$PRIV/$SRC/files" "$PRIV/$SRC/files/code" 2>&1
    am force-stop "$DST" 2>&1
    mkdir -p "$PRIV/$DST/files"
    for part in code config aes_keys.txt; do
        from="$PRIV/$SRC/files/$part"
        to="$PRIV/$DST/files/$part"
        [ -e "$from" ] || { say "the official app has no $part"; continue; }
        if [ -d "$from" ]; then
            if mkdir -p "$to" && cp -R "$from/." "$to/"; then
                private=$((private + 1))
                say "copied $part"
            else
                say "FAILED copying $part"
            fi
        elif cp "$from" "$to"; then
            private=$((private + 1))
            say "copied $part"
        else
            say "FAILED copying $part"
        fi
    done
    # owned and labelled as the app's own files are, the label's categories
    # with it: without them the app may not open what was copied
    gid=$(stat -c %g "$PRIV/$DST")
    chown -R "$uid:$gid" "$PRIV/$DST/files" 2>&1
    label=$(stat -c %C "$PRIV/$DST" 2>/dev/null)
    [ -n "$label" ] && [ "$label" != "?" ] && chcon -R "$label" "$PRIV/$DST/files" 2>&1
    say "the test app's private files now, labelled $label:"
    ls -laZ "$PRIV/$DST/files" "$PRIV/$DST/files/code" 2>&1
    code=$(ls "$PRIV/$DST/files/code" 2>/dev/null | grep -c '\.so$')
else
    say "the apps' private folders are closed to this script:"
    ls -ld /data/data /data/user/0 "/data/data/$SRC" "/data/data/$SRC/files" "/data/data/$DST" 2>&1
fi
say "$code games' built code in the test app"

sync
rm -f "$LOCK"
if [ "$seen" -eq 0 ]; then
    say "RESULT: FAILED. No games of the official app were found"
elif [ "$failed" -gt 0 ]; then
    say "RESULT: $failed of $seen games FAILED to copy, see above. $code games have their built code"
elif [ "$code" -eq 0 ]; then
    say "RESULT: games and saves are there, built code is NOT. In the test app: Build games > the games built already > build each"
else
    say "RESULT: done. $seen games ($copied new), built code for $code, $private of 3 private parts. Open Pocket Native (test)"
fi
