#!/usr/bin/env bash
#
# stub-steamify.sh - test double for the real steamify.sh bundle.
#
# The test books install this as the role's steamify_script_path (via the
# file:// URL), so the role's download task and command run execute for
# real while the wizard's conversion logic is replaced by cheap
# behaviours, recorded argv included.
#
# Behaviours (read from ~/.cache/steamify-test/behaviour):
#   silent        do nothing (default; missing file counts as silent)
#   touch         create the conversion marker files (restart detection)
#   print-restart print a restart line to stdout (output fallback signal)
#   fail          exit 1 after a stderr message
#
# Every run appends its arguments to ~/.cache/steamify-test/argv.log,
# space-joined raw (printf %q escapes commas on newer bash, which would
# defeat substring assertions on --options).

set -uo pipefail

TEST_DIR="$HOME/.cache/steamify-test"
mkdir -p "$TEST_DIR"
printf '%s ' "$@" >> "$TEST_DIR/argv.log"
echo >> "$TEST_DIR/argv.log"

behaviour="silent"
[ -f "$TEST_DIR/behaviour" ] && behaviour="$(cat "$TEST_DIR/behaviour")"

case "$behaviour" in
  touch)
    mkdir -p "$HOME/.config/plasmalogin.conf.d"
    touch "$HOME/.config/plasmalogin.conf.d/10-gamescope-autologin.conf"
    mkdir -p "$HOME/.local/state"
    touch "$HOME/.local/state/steamify"
    ;;
  print-restart)
    echo "A restart is required for the changes to take effect."
    ;;
  fail)
    echo "stub: simulating a wizard failure" >&2
    exit 1
    ;;
esac

exit 0
