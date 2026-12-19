#!/usr/bin/env bash
set -euo pipefail

BRANCH=$(git rev-parse --abbrev-ref HEAD)

echo "Finding latest build run on branch '$BRANCH'..."
RUN_ID=$(gh run list --workflow=build-branch.yml --branch="$BRANCH" --limit=1 --json databaseId --jq '.[0].databaseId')

if [ -z "$RUN_ID" ]; then
  echo "No workflow runs found for branch '$BRANCH'."
  exit 1
fi

echo "Watching run $RUN_ID..."
gh run watch "$RUN_ID"

STATUS=$(gh run view "$RUN_ID" --json conclusion --jq '.conclusion')
if [ "$STATUS" != "success" ]; then
  echo "Build failed (status: $STATUS)."
  echo "Download reports with: gh run download $RUN_ID -n reports"
  exit 1
fi

echo "Downloading bitstream and reports..."
SAFE_BRANCH=$(printf '%s' "$BRANCH" | sed 's#[^A-Za-z0-9._-]#-#g')
mkdir -p build_output
STAGE=$(mktemp -d build_output/download.XXXXXXXX)
trap 'rm -rf "$STAGE"' EXIT
gh run download "$RUN_ID" -n "package-$SAFE_BRANCH" -D "$STAGE"
unzip -p "$STAGE"/mincer_ray.GBA_*.zip Cores/mincer_ray.GBA/bitstream.rbf_r > "$STAGE/bitstream.rbf_r"
test -s "$STAGE/bitstream.rbf_r"
mv "$STAGE/bitstream.rbf_r" build_output/bitstream.rbf_r
gh run download "$RUN_ID" -n reports -D build_output || echo "Reports unavailable."

echo "Done! Bitstream at build_output/bitstream.rbf_r"
