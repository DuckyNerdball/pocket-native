#!/system/bin/sh
# Copies the games, saves, built game code and settings of the official
# Pocket Native app into "Pocket Native (test)", so the test app shows the
# same games without building them again.
#
# Run as root: Settings > Thor Settings > Run script as Root, at the bottom. It only reads from the
# official app and only writes into the test app. Nothing is deleted.
# Open "Pocket Native (test)" once before running this, then close it.

SRC=io.github.pocketnative
DST=io.github.pocketnative.test

say() { echo "[pocket-native-copy] $*"; }

if [ "$(id -u)" != "0" ]; then
    say "this needs root: use AYN Settings > Run script as Root"
    exit 1
fi
if [ ! -d "/data/data/$SRC" ]; then
    say "the official app's data is not there ($SRC)"
    exit 1
fi
if [ ! -d "/data/data/$DST" ]; then
    say "install Pocket Native (test), open it once, close it, then run this again"
    exit 1
fi

am force-stop "$SRC" 2>/dev/null
am force-stop "$DST" 2>/dev/null

uid=$(stat -c %u "/data/data/$DST")
gid=$(stat -c %g "/data/data/$DST")
say "the test app runs as uid $uid"

# 1. the games and their saves, on the internal storage and on any card
copied=0
for root in /data/media/0 /mnt/media_rw/*; do
    from="$root/Android/data/$SRC/files/games"
    to="$root/Android/data/$DST/files/games"
    [ -d "$from" ] || continue
    mkdir -p "$to"
    for game in "$from"/*; do
        [ -d "$game" ] || continue
        name=$(basename "$game")
        if [ -e "$to/$name" ]; then
            say "kept what the test app already has: $name"
            continue
        fi
        say "copying game $name from $root (large files, this can take minutes)"
        cp -R "$game" "$to/$name" && copied=$((copied + 1))
    done
    # the test app's own folder, owned as Android expects: the app's uid and
    # the shared-storage group
    chown -R "$uid:1078" "$root/Android/data/$DST" 2>/dev/null
    chmod -R ug+rwX "$root/Android/data/$DST" 2>/dev/null
    restorecon -R "$root/Android/data/$DST" 2>/dev/null
done
say "$copied game folders copied"

# 2. the code built on the device, the console keys and the settings
for part in code config aes_keys.txt; do
    from="/data/data/$SRC/files/$part"
    to="/data/data/$DST/files/$part"
    [ -e "$from" ] || continue
    if [ -d "$from" ]; then
        mkdir -p "$to"
        cp -R "$from/." "$to/"
    else
        cp "$from" "$to"
    fi
    say "copied $part"
done
chown -R "$uid:$gid" "/data/data/$DST/files"
restorecon -RF "/data/data/$DST/files"

say "done. Open Pocket Native (test): the games should be listed."
say "the official app and its data were not changed."
