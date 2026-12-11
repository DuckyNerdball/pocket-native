#!/bin/bash
# inside.sh <out.apk> <keystore> [package]: the Android app, built in the
# container: /src the repository, read only, /work the scratch space kept
# between builds.
set -euo pipefail
out="$1" keystore="$2" package="${3:-io.github.pocketnative}"
cd /src
cargo build --release --locked --target aarch64-linux-android -p pocket-native-android
"$NDK_BIN/llvm-strip" -o /work/libpocketnative.so "$CARGO_TARGET_DIR/aarch64-linux-android/release/libpocketnative.so"
# the titles: profiles, and the overrides and shader lists a game built
# on the phone takes
rm -rf /work/assets && mkdir -p /work/assets
cp -r titles /work/assets/
# the licenses, as the kit puts them beside the program
python3 tools/third_party.py /work/assets/THIRD_PARTY_LICENSES.txt pocket-native-android aarch64-linux-android >/dev/null
cp LICENSE CREDITS.md assets/fonts/OFL.txt /work/assets/
# the script that brings the official app's games over to a test build,
# which the test app saves to Downloads for the handheld's root script runner
# the handheld's root runner takes a file a line at a time, so the script is
# one command line that runs its body, and the body as comment lines
{ cat scripts/android/bring-over-launcher.sh; sed 's/^/#:/' scripts/android/bring-over-body.sh; } > /work/assets/pn-bring-over.sh
# the compiler a game is built with on the phone
cp /work/llvm-*-android.zip /work/assets/
label="Pocket Native"
[ "$package" = io.github.pocketnative ] || label="Pocket Native (test)"
bash scripts/android/make_apk.sh "$package" "$label" /work/libpocketnative.so /work/assets "$out" "$keystore"
