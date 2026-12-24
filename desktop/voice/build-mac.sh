#!/usr/bin/env bash
# "Foorsa Voice" (foorsa-voice.cc) for Apple and Intel Macs in one file, and the ONNX Runtime library it uses.
#   desktop/voice/build-mac.sh <outDir>
# 1.23.2 is the last ONNX Runtime with one library for both kinds of Mac. It needs macOS 13.4: on an older
# Mac the app goes on without voice cleaning.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out="${1:?usage: build-mac.sh <outDir>}"
version=1.23.2
sha256=49ae8e3a66ccb18d98ad3fe7f5906b6d7887df8a5edd40f49eb2b14e20885809
name="onnxruntime-osx-universal2-$version"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
curl -fsSL --retry 3 -o "$work/runtime.tgz" "https://github.com/microsoft/onnxruntime/releases/download/v$version/$name.tgz"
echo "$sha256  $work/runtime.tgz" | shasum -a 256 -c - >/dev/null
tar -xzf "$work/runtime.tgz" -C "$work"
for arch in arm64 x86_64; do
  clang++ -std=c++17 -O2 -Wall -Wextra -target "$arch-apple-macos12.0" -isystem "$work/$name/include" "$here/foorsa-voice.cc" -o "$work/$arch"
done
mkdir -p "$out"
lipo -create "$work/arm64" "$work/x86_64" -output "$out/Foorsa Voice"
cp "$work/$name/lib/libonnxruntime.$version.dylib" "$out/"
chmod 755 "$out/Foorsa Voice" "$out/libonnxruntime.$version.dylib"
lipo -info "$out/Foorsa Voice"
lipo -info "$out/libonnxruntime.$version.dylib"
