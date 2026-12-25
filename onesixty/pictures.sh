#!/bin/bash
# pictures.sh <folder> <results…>: takes the pictures and the log of the device tests out of their results (.github/workflows/onesixty-testflight.yml).
set -uo pipefail
target=$1; shift
mkdir -p "$target"
for x in "$@"; do
  [[ -f "$RUNNER_TEMP/$x.log" ]] && cp "$RUNNER_TEMP/$x.log" "$target/$x.txt"
  [[ -d "$RUNNER_TEMP/$x.xcresult" ]] || continue
  xcrun xcresulttool export attachments --path "$RUNNER_TEMP/$x.xcresult" --output-path "$RUNNER_TEMP/out-$x" > /dev/null || continue
  python3 - "$RUNNER_TEMP/out-$x" "$target" <<'PY'
import json, os, re, subprocess, sys
source, target = sys.argv[1:]
for test in json.load(open(f"{source}/manifest.json")):
    for a in test["attachments"]:
        name = re.sub(r"_\d+_[0-9A-F-]{36}(\.\w+)$", r"\1", a.get("suggestedHumanReadableName") or a["exportedFileName"])
        if name.lower().startswith("note"):
            with open(f"{target}/notes.txt", "a") as notes: notes.write(open(f"{source}/{a['exportedFileName']}", encoding="utf8", errors="replace").read().strip() + "\n")
            continue
        if not name.lower().endswith((".png", ".jpg", ".jpeg", ".heic")): continue
        if not name.startswith(("Online", "Taps", "Night", "Tour", "Keeping", "Offline")): name = f"failed-{test['testIdentifier'].split('/')[-1].strip('()')}-{name}"
        subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "80", "-Z", "1400", f"{source}/{a['exportedFileName']}", "--out", f"{target}/{os.path.splitext(name)[0]}.jpg"], stdout=subprocess.DEVNULL)
PY
done
[[ -f "$target/notes.txt" ]] && cat "$target/notes.txt"
ls "$target" | head -80
