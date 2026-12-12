#!/bin/sh
set -eu
root="$SRCROOT/build/debian/root.tar.gz"
target="$BUILT_PRODUCTS_DIR/$CONTENTS_FOLDER_PATH/root.tar.gz"
if [ ! -s "$root" ]; then
    # Provision the image with a native macOS helper, outside the iOS SDK.
    env -i HOME="$HOME" PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH" \
        python3 "$SRCROOT/tools/debian/build.py"
fi
if cmp -s "$root" "$target"; then exit 0; fi
tmp=$(mktemp "$target.XXXXXX")
trap 'rm -f "$tmp"' EXIT
cp "$root" "$tmp"
chmod 644 "$tmp"
mv "$tmp" "$target"
