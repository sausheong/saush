#!/bin/sh
# Exercise the exported image after a fresh import, without network access.
set -eu
cd "$(dirname "$0")/../.."
build=build/debian/host
ninja -C "$build" ish tools/fakefsify
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
clang --target=aarch64-linux-gnu -nostdlib -static -fuse-ld=lld tools/debian/neon.S -o "$work/neon"
"$build/tools/fakefsify" build/debian/root.tar.gz "$work/root"
"$build/ish" -f "$work/root" /bin/sh -ec '
    test "$(dpkg --print-architecture)" = arm64
    test -x /sbin/init && test -x /usr/local/bin/saush-login
    test -d /usr/share/perl/5.40.1/Pod
    test -d /usr/share/perl/5.40.1/pod
    test ! -e /opt/debs
    dpkg --audit >/tmp/audit
    test ! -s /tmp/audit
    mkdir /tmp/Sys /tmp/sys /tmp/~Sys
    echo marker >/tmp/Sys/Name
    mv /tmp/Sys /tmp/sYs
    test "$(cat /tmp/sYs/Name)" = marker
    test ! -e /tmp/sys/Name
    cat >/tmp/neon
    chmod +x /tmp/neon
    /tmp/neon
    echo PASS
' <"$work/neon" >"$work/result"
grep -x PASS "$work/result"
