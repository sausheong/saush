#!/bin/sh
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
rev=201bda7bf531e8622d9f2a06f82237619371dbc0
src=$(mktemp -d)
trap 'rm -rf "$src"' EXIT
git clone -q "${HAND_SOURCE:-https://github.com/sausheong/hand.git}" "$src"
cd "$src"
git checkout -q "$rev"
git apply "$root/tools/hand/saush-settings.patch"
git apply "$root/tools/hand/saush-status.patch"
git apply "$root/tools/hand/saush-debian.patch"
export GOOS=linux GOARCH=arm64 CGO_ENABLED=0
go build -trimpath -ldflags="-s -w -X main.version=v0.3.4 -X main.buildCommit=$rev" -o "$root/app/Hand/hand-linux-arm64" ./cmd/hand
cd "$root/tools/sftp-browser"
go build -trimpath -ldflags="-s -w" -o "$root/app/Hand/sftp-browser" .
