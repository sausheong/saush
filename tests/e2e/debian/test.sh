#!/bin/sh
set -eu
. /etc/os-release
echo "$ID"
dpkg --print-architecture
test -x /usr/local/bin/saush-login
for tool in apt bash ssh sftp; do
    command -v "$tool" >/dev/null
    echo "$tool"
done
