#!/usr/bin/env bash
#
# run.sh - run the steamify role's test suite against the QEMU test VM.
#
# Usage: run.sh [--wizard] [--reboot] [--keep-vm]
#
#   --wizard   also run the real-wizard smoke test (heavy: Plasma + the
#              full conversion, 30-60 min on a fresh overlay)
#   --reboot   let the wizard smoke test reboot the VM after converting
#   --keep-vm  leave the VM running after the run (for debugging; a
#              failing run keeps it too)
#
# Without arguments: the stub tests (preflight + role logic). The VM is
# brought up (disposable overlay over the cached base image) and, unless
# kept or a test failed, taken down again.

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 1

VM="$ROOT/tests/vm/vm.sh"
INVENTORY="$ROOT/tests/vm/tmp/inventory.yml"

WIZARD=0
REBOOT=0
KEEP=0
for arg in "$@"; do
  case "$arg" in
    --wizard) WIZARD=1 ;;
    --reboot) REBOOT=1; WIZARD=1 ;;
    --keep-vm) KEEP=1 ;;
    *) echo "usage: run.sh [--wizard] [--reboot] [--keep-vm]" >&2; exit 2 ;;
  esac
done

FAILED=0
run() {
  echo
  echo "==================================================================="
  echo "==> $*"
  echo "==================================================================="
  ansible-playbook -i "$INVENTORY" "$@" || FAILED=1
}

"$VM" up

run "tests/test_preflight.yml"
run "tests/test_run.yml"

if [ "$WIZARD" -eq 1 ]; then
  run "tests/test_wizard.yml" -e "steamify_cachyos_wizard_reboot=$REBOOT"
fi

if [ "$FAILED" -eq 0 ] && [ "$KEEP" -eq 0 ]; then
  "$VM" down
elif [ "$FAILED" -ne 0 ]; then
  echo
  echo "FAILURES: VM left running for debugging: ssh -p ${STEAMIFY_VM_PORT:-2222} -i tests/vm/tmp/id_ed25519 ${STEAMIFY_VM_USER:-cachyos}@127.0.0.1"
  echo "Take it down with: tests/vm/vm.sh down"
fi

if [ "$FAILED" -ne 0 ]; then
  exit 1
fi
echo
echo "All test books passed."
