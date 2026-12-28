#!/bin/sh
# Writes the npm package to dist: the library, and the panel for Apple silicon and Intel.
set -eu
cd "$(dirname "$0")/.."
rm -rf dist
npx tsc -p host/tsconfig.build.json
set -- -c release --arch arm64 --arch x86_64 --product chatlet
swift build "$@"
cp "$(swift build "$@" --show-bin-path)/chatlet" dist/chatlet
strip -x dist/chatlet
# Stripping breaks the signature, and Apple silicon runs nothing unsigned.
codesign --force --sign - dist/chatlet
