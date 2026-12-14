#!/usr/bin/env bash
#
# release.sh - changesets mechanics for the steamify role.
#
#   release.sh next-version   print the version the pending changesets bump to
#   release.sh bump           apply them: update CHANGELOG.md, delete the
#                             consumed files
#
# The role's version lives in its v* git tags (how Ansible Galaxy roles
# version), not in meta. Pending changesets are .changeset/*.md minus the
# README; each carries a frontmatter `type:` (major | minor | patch;
# highest wins) and a body whose first line becomes the changelog bullet.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

CHANGELOG="CHANGELOG.md"
CHANGES_DIR=".changeset"

pending() {
  find "$CHANGES_DIR" -maxdepth 1 -name '*.md' ! -name 'README.md' | sort
}

current_version() {
  # The newest v* tag; 0.0.0 before the first release.
  git describe --tags --abbrev=0 --match 'v*' 2>/dev/null | sed 's/^v//' || echo "0.0.0"
}

# Bump one X.Y.Z number by the given type.
bump_version() {
  local version="$1" type="$2" major minor patch
  IFS='.' read -r major minor patch <<<"$version"
  case "$type" in
    major) major=$((major + 1)); minor=0; patch=0 ;;
    minor) minor=$((minor + 1)); patch=0 ;;
    patch) patch=$((patch + 1)) ;;
    *) echo "error: unknown changeset type: $type" >&2; exit 1 ;;
  esac
  echo "$major.$minor.$patch"
}

# The strongest bump among the pending changesets decides the release.
highest_type() {
  local types type best=patch
  types="$(pending | xargs grep -h '^type:' 2>/dev/null | cut -d' ' -f2 || true)"
  [ -n "$types" ] || { echo "$best"; return; }
  best="patch"
  for type in $types; do
    case "$type:$best" in
      minor:patch | major:* ) best="$type" ;;
    esac
  done
  echo "$best"
}

cmd_next_version() {
  local current highest
  [ -n "$(pending)" ] || { echo "no pending changesets" >&2; exit 1; }
  current="$(current_version)"
  [ -n "$current" ] || { echo "error: no version: field in $META" >&2; exit 1; }
  highest="$(highest_type)"
  bump_version "$current" "$highest"
}

cmd_bump() {
  local next heading description
  [ -n "$(pending)" ] || { echo "no pending changesets, nothing to bump"; exit 0; }
  next="$(cmd_next_version)"
  heading="## $next - $(date +%F)"

  {
    echo "$heading"
    echo
    while IFS= read -r cs; do
      # Skip the frontmatter, take the body's lines as one bullet.
      description="$(awk 'body && NF {printf "%s ", $0} /^---$/{n++} n>=2 {body=1} END{print ""}' "$cs" | sed 's/ *$//')"
      echo "- $description"
    done < <(pending)
    echo
    [ -f "$CHANGELOG" ] && cat "$CHANGELOG" || true
  } > "$CHANGELOG.next"
  mv "$CHANGELOG.next" "$CHANGELOG"

  while IFS= read -r cs; do rm -f "$cs"; done < <(pending)

  echo "prepared release $next (see $CHANGELOG; the tag is applied after merge)"
}

case "${1:-}" in
  next-version) cmd_next_version ;;
  bump) cmd_bump ;;
  *) echo "usage: release.sh <next-version|bump>" >&2; exit 2 ;;
esac
