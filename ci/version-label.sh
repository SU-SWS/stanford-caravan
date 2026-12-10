#!/usr/bin/env bash
# Label a pull request major, minor or patch from the change to the version in
# the extension's *.info.yml file between the pull request's base and head.
# The other two labels are removed, and all three when the version doesn't
# change, because release workflows tag a release for a merged pull request
# with one of them. When either commit has no X.Y.Z version in the info file,
# the labels are left alone.
#
# Usage: version-label.sh <extension dir>
#
# Environment:
#   PR_NUMBER   The pull request.
#   BASE_SHA    The commit to compare against: the base branch's head.
#   HEAD_SHA    The pull request's head commit.
#   INFO_FILE   Optional. The info file, relative to the extension directory.
#               Defaults to its root *.info.yml file.
#   GH_TOKEN, GH_REPO   For gh, which reads and edits the labels.
#   GITHUB_OUTPUT       Optional. Gets label=<major|minor|patch|> when set.
#
# Both commits must be in the extension directory's git repository.
set -euo pipefail
# shellcheck source=lib.sh
source "$(dirname "$0")/lib.sh"

EXT_DIR="$1"
INFO_FILE="${INFO_FILE:-$(ext_name "$EXT_DIR").info.yml}"

# Prints the "major minor patch" numbers of the version at commit $1, or
# nothing when the file or version is missing.
version_at() {
  git -C "$EXT_DIR" show "$1:$INFO_FILE" 2>/dev/null \
    | sed -nE "s/^version:[[:space:]]*['\"]?([0-9]+)\.([0-9]+)\.([0-9]+).*/\1 \2 \3/p" \
    | head -n 1 || true
}

read -r old_major old_minor old_patch <<< "$(version_at "$BASE_SHA")" || true
read -r new_major new_minor new_patch <<< "$(version_at "$HEAD_SHA")" || true
echo "$INFO_FILE version: ${old_major:-?}.${old_minor:-?}.${old_patch:-?} -> ${new_major:-?}.${new_minor:-?}.${new_patch:-?}"

if [ -z "${old_major:-}" ] || [ -z "${new_major:-}" ]; then
  echo "::warning::No X.Y.Z version in $INFO_FILE at both commits. Leaving the labels alone."
  exit 0
fi

label=""
if [ "$new_major" != "$old_major" ]; then
  label="major"
elif [ "$new_minor" != "$old_minor" ]; then
  label="minor"
elif [ "$new_patch" != "$old_patch" ]; then
  label="patch"
fi
echo "Version label: ${label:-none}"
if [ -n "${GITHUB_OUTPUT:-}" ]; then
  echo "label=$label" >> "$GITHUB_OUTPUT"
fi

current=$(gh pr view "$PR_NUMBER" --json labels --jq '.labels[].name')
args=()
for name in major minor patch; do
  if [ "$name" = "$label" ]; then
    grep -qx "$name" <<< "$current" || args+=(--add-label "$name")
  elif grep -qx "$name" <<< "$current"; then
    args+=(--remove-label "$name")
  fi
done
if [ ${#args[@]} -gt 0 ]; then
  gh pr edit "$PR_NUMBER" "${args[@]}"
fi
