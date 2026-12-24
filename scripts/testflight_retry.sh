#!/usr/bin/env bash
# Runs a TestFlight release's `ios` job again when GitHub never gave it a machine
# (.github/workflows/testflight-retry.yml). RUN_ID, else the id in .github/testflight-retry.txt.
set -euo pipefail

repo=${GITHUB_REPOSITORY:?}
# GitHub runs one run at most 50 times.
max_attempts=${MAX_ATTEMPTS:-45}
run=${RUN_ID:-}
[ -n "$run" ] || run=$(head -n1 .github/testflight-retry.txt | tr -d '[:space:]')
[[ "$run" =~ ^[0-9]+$ ]] || { echo "::error::'$run' is not a run id"; exit 1; }

say() { echo "$1"; [ -z "${GITHUB_STEP_SUMMARY:-}" ] || echo "$1" >> "$GITHUB_STEP_SUMMARY"; }

read -r path branch event attempt sha < <(gh api "repos/$repo/actions/runs/$run" \
  --jq '[(.path|split("@")[0]), .head_branch, .event, .run_attempt, .head_sha] | join(" ")')
# The file that says each app's version, and what starts a release of it. The public app's first one is
# started by hand, once its App Store Connect record exists (public-app/README.md).
case "$path:$event" in
  .github/workflows/testflight.yml:push) version_file=pubspec.yaml ;;
  .github/workflows/public-testflight.yml:push|.github/workflows/public-testflight.yml:workflow_dispatch) version_file=public-app/version.yaml ;;
  .github/workflows/crm-testflight.yml:push|.github/workflows/crm-testflight.yml:workflow_dispatch) version_file=crm/pubspec.yaml ;;
  *) version_file= ;;
esac
if [ -z "$version_file" ] || [ "$branch" != main ]; then
  echo "::error::Run $run is not a TestFlight release from main"; exit 1
fi

version_at() { gh api "repos/$repo/contents/$version_file?ref=$1" --jq .content | base64 -d | grep -m1 '^version:'; }
if [ "$(version_at "$sha")" != "$(version_at main)" ]; then
  say "main has moved past this version: run $run is left as it is."; exit 0
fi

read -r job status conclusion runner steps < <(gh api "repos/$repo/actions/runs/$run/jobs?filter=latest&per_page=100" \
  --jq '[.jobs[] | select(.name == "ios")][0] | [.id, .status, (.conclusion // "none"), (.runner_id // 0), (.steps | length)] | join(" ")')
if [ "$status" != completed ] || [ "$conclusion" = success ] || [ "$conclusion" = skipped ]; then
  say "The iPhone job of run $run is '$status/$conclusion': nothing to ask again."; exit 0
fi
if [ "$runner" != 0 ] || [ "$steps" != 0 ]; then
  say "The iPhone job of run $run had a machine and ended '$conclusion': a real failure, left for a person."; exit 0
fi
if [ "$attempt" -ge "$max_attempts" ]; then
  echo "::error::No Xcode 27 machine in $attempt attempts for run $run"; exit 1
fi
gh api -X POST "repos/$repo/actions/jobs/$job/rerun" > /dev/null
say "GitHub had no Xcode 27 machine for run $run (attempt $attempt): asked again."
