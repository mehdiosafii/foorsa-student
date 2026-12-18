#!/usr/bin/env bash
# Signs Foorsa.app ad hoc, inside out, with the entitlements each part needs: the app the
# sandbox (entitlements.plist), every helper, framework and library inside it the app's own
# sandbox (entitlements.inherit.plist). Apple's export (xcodebuild -exportArchive, cloud
# signing) then signs it again for the store with the entitlements each binary carries.
#   desktop/mas/sign-adhoc.sh <Foorsa.app>
set -euo pipefail
app="${1:?usage: sign-adhoc.sh <Foorsa.app>}"
here=$(cd "$(dirname "$0")" && pwd)
inherit="$here/entitlements.inherit.plist"
# Frameworks (Electron, its helpers, the notifier) and Library (the login item helper).
roots=()
for d in "$app/Contents/Frameworks" "$app/Contents/Library"; do [[ -d "$d" ]] && roots+=("$d"); done
sign() { codesign --force --sign - --timestamp=none "$@"; }
# Loose libraries and executables first, then the bundles that hold them, deepest first.
while IFS= read -r -d '' f; do
  if file -b "$f" | grep -q 'Mach-O'; then sign --entitlements "$inherit" "$f"; fi
done < <(find "${roots[@]}" -type f \( -name '*.dylib' -o -name '*.so' -o -name '*.node' -o -perm -111 \) -not -path '*/_CodeSignature/*' -print0)
while IFS= read -r b; do
  sign --entitlements "$inherit" "$b"
done < <(find "${roots[@]}" -type d \( -name '*.framework' -o -name '*.app' \) -print | awk '{ print length, $0 }' | sort -rn | cut -d' ' -f2-)
sign --entitlements "$here/entitlements.plist" "$app"
codesign --verify --deep --strict "$app"
echo "Signed ad hoc: $app"
