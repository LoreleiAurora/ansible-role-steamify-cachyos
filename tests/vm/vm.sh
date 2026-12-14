#!/usr/bin/env bash
#
# vm.sh - the portable QEMU test VM for the steamify Ansible role.
#
# Boots a disposable CachyOS VM (CachyOS Server-Edition cloud image with a
# copy-on-write overlay per run) under QEMU, with user-mode networking and
# a forwarded SSH port, and writes the Ansible inventory every test book
# runs against. Works on macOS (HVF), Linux (KVM, TCG fallback) and
# Windows (WHPX, TCG fallback) - the only per-OS differences are the qemu
# binary name and the ISO tool used for the cloud-init seed.
#
# Usage: vm.sh <up|down|status|ssh|clean>
#
# Configuration (environment variables, all optional):
#   STEAMIFY_VM_PORT   host SSH port          (default 2222)
#   STEAMIFY_VM_USER   VM login user          (default cachyos)
#   STEAMIFY_VM_CPUS   vCPUs                  (default 2)
#   STEAMIFY_VM_MEM    memory in MiB          (default 4096)
#   STEAMIFY_VM_DISK   overlay disk size      (default 20G)
#   STEAMIFY_VM_WAIT   SSH wait timeout, s    (default 900)
#   STEAMIFY_VM_BASE   path to the base image (default: downloaded once)

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$ROOT/tests/vm/tmp"

BASE_URL="https://github.com/CachyOS/Server-Edition/releases/latest/download"
BASE_NAME="cachyos-server-x86-64.qcow2"
BASE_IMAGE="${STEAMIFY_VM_BASE:-$TMP/$BASE_NAME}"
OVERLAY="$TMP/overlay.qcow2"
SEED="$TMP/seed.iso"
KEY="$TMP/id_ed25519"
INVENTORY="$TMP/inventory.yml"
SERIAL_LOG="$TMP/serial.log"
QEMU_OUT="$TMP/qemu.out"
PID_FILE="$TMP/qemu.pid"

SSH_PORT="${STEAMIFY_VM_PORT:-2222}"
SSH_USER="${STEAMIFY_VM_USER:-cachyos}"
CPUS="${STEAMIFY_VM_CPUS:-2}"
MEM_MB="${STEAMIFY_VM_MEM:-4096}"
DISK_GB="${STEAMIFY_VM_DISK:-20}"
SSH_WAIT="${STEAMIFY_VM_WAIT:-1800}"

usage() {
  echo "usage: $0 <up|down|status|ssh|clean>" >&2
  exit 2
}

msg() { echo "==> $*"; }
die() { echo "error: $*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Portability helpers
# ---------------------------------------------------------------------------

QEMU_BIN="qemu-system-x86_64"
command -v "$QEMU_BIN" >/dev/null 2>&1 || QEMU_BIN="qemu-system-x86_64.exe"
# qemu is only needed to boot or talk to a running VM; down and clean
# must always work (CI teardown cannot depend on the binary being there).
case "${1:-}" in
  down|clean|status) ;;
  *)
    command -v "$QEMU_BIN" >/dev/null 2>&1 || {
      case "$(uname -s)" in
        Darwin) die "qemu not found - install it: brew install qemu" ;;
        Linux) die "qemu not found - install it: apt install qemu-system-x86 (or your distro's equivalent)" ;;
        *) die "qemu not found - install it: choco install qemu, or 'pacman -S mingw-w64-ucrt-x86_64-qemu' in MSYS2" ;;
      esac
    }
    ;;
esac

# Pick the fastest accelerator qemu reports as available: KVM (Linux),
# WHPX (Windows), HVF (macOS), TCG (emulation, slow but everywhere).
pick_accel() {
  local available pref
  available="$("$QEMU_BIN" -accel help 2>/dev/null | head -1 | sed 's/^Possible accelerators: //' || true)"
  [ -n "$available" ] || available="tcg"
  for pref in kvm whpx hvf tcg; do
    if grep -qw "$pref" <<<"$available"; then      if [ "$pref" = "kvm" ] && [ ! -w /dev/kvm ]; then continue; fi
      echo "$pref"
      return 0
    fi
  done
  echo "tcg"
}

# Build the NoCloud seed ISO from tests/vm/cloud-init/. The volume label
# must be "cidata" for cloud-init to pick it up. Tries the usual suspects
# per OS; every one of them can label the volume.
build_seed() {
  local tools tool srcdir="$TMP/cloud-init"
  mkdir -p "$srcdir"
  rm -f "$SEED"

  # user-data is generated: it stages this run's public key for both the
  # regular user and root (root SSH is only needed by the preflight tests)
  # and guarantees the passwordless sudo the wizard requires.
  cat > "$srcdir/meta-data" <<'EOF'
instance-id: steamify-role-test
local-hostname: steamify-test
EOF
  cat > "$srcdir/user-data" <<EOF
#cloud-config
disable_root: false
ssh_pwauth: false
ssh_authorized_keys:
  - $(cat "$KEY.pub")
users:
  - default
write_files:
  - path: /etc/sudoers.d/steamify-test
    content: |
      $SSH_USER ALL=(ALL) NOPASSWD: ALL
      root ALL=(ALL) NOPASSWD: ALL
    owner: root:root
    permissions: "0440"
  - path: /root/.ssh/authorized_keys
    content: |
      $(cat "$KEY.pub")
    owner: root:root
    permissions: "0600"
runcmd:
  - [chmod, "700", /root/.ssh]
  - [bash, -c, "command -v python3 >/dev/null 2>&1 || pacman -Sy --noconfirm python"]
EOF

  tools=(cloud-localds xorriso genisoimage mkisofs)
  for tool in "${tools[@]}"; do
    if command -v "$tool" >/dev/null 2>&1; then
      case "$tool" in
        cloud-localds)
          cloud-localds "$SEED" "$srcdir/user-data" "$srcdir/meta-data" ;;
        xorriso)
          xorriso -as mkisofs -o "$SEED" -volid cidata -joliet -rock "$srcdir/user-data" "$srcdir/meta-data" ;;
        *)
          "$tool" -output "$SEED" -volid cidata -joliet -rock \
            "$srcdir/user-data" "$srcdir/meta-data" ;;
      esac
      msg "seed ISO built with $tool"
      return 0
    fi
  done

  if [ "$(uname -s)" = "Darwin" ] && command -v hdiutil >/dev/null 2>&1; then
    hdiutil makehybrid -iso -joliet -default-volume-name cidata \
      -o "$SEED" "$srcdir" >/dev/null
    msg "seed ISO built with hdiutil"
    return 0
  fi

  die "no ISO tool found (need cloud-localds, xorriso, genisoimage, mkisofs, or hdiutil on macOS)"
}

# ---------------------------------------------------------------------------
# Base image
# ---------------------------------------------------------------------------

fetch_base() {
  if [ -f "$BASE_IMAGE" ]; then
    return 0
  fi
  mkdir -p "$TMP"
  msg "downloading CachyOS server cloud image (~520 MiB, cached in tests/vm/tmp/)"
  curl -fL --retry 3 -o "$TMP/$BASE_NAME" "$BASE_URL/$BASE_NAME"
  curl -fL --retry 3 -o "$TMP/SHA256SUMS" "$BASE_URL/SHA256SUMS"
  (cd "$TMP" && sha256sum --ignore-missing -c SHA256SUMS) \
    || die "base image failed its SHA-256 check; delete $TMP and retry"
}

# ---------------------------------------------------------------------------
# Commands
# ---------------------------------------------------------------------------

qemu_running() {
  [ -f "$PID_FILE" ] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null
}

cmd_up() {
  local accel cpu_arg

  fetch_base

  msg "preparing SSH key"
  mkdir -p "$TMP"
  [ -f "$KEY" ] || ssh-keygen -t ed25519 -N '' -f "$KEY" -C steamify-role-test -q

  msg "building cloud-init seed"
  build_seed

  if qemu_running; then
    msg "VM already running (pid $(cat "$PID_FILE"))"
  else
    msg "creating overlay disk (${DISK_GB}G, copy-on-write over the base image)"
    rm -f "$OVERLAY" "$SERIAL_LOG" "$QEMU_OUT"
    if command -v qemu-img >/dev/null 2>&1; then
      QIMG=qemu-img
    elif command -v qemu-img.exe >/dev/null 2>&1; then
      QIMG=qemu-img.exe
    else
      die "qemu-img not found"
    fi
    "$QIMG" create -f qcow2 -b "$BASE_IMAGE" -F qcow2 "$OVERLAY" "${DISK_GB}G" >/dev/null

    accel="$(pick_accel)"
    [ "$accel" = "tcg" ] && msg "warning: no hardware virtualization found, booting under TCG (slow)"
    cpu_arg="host"
    [ "$accel" = "tcg" ] && cpu_arg="max"
    msg "booting VM (accel=$accel, ${CPUS} cpus, ${MEM_MB} MiB, ssh on 127.0.0.1:$SSH_PORT)"
    "$QEMU_BIN" \
      -accel "$accel" -machine q35 \
      -cpu "$cpu_arg" \
      -m "$MEM_MB" -smp "$CPUS" \
      -drive file="$OVERLAY",if=virtio,format=qcow2 \
      -drive file="$SEED",format=raw,readonly=on,if=virtio \
      -netdev "user,id=net0,hostfwd=tcp:127.0.0.1:$SSH_PORT-:22" \
      -device virtio-net-pci,netdev=net0 \
      -display none \
      -serial "file:$SERIAL_LOG" \
      < /dev/null >> "$QEMU_OUT" 2>&1 &
    echo $! > "$PID_FILE"

    msg "waiting for SSH (first boot runs cloud-init; up to ${SSH_WAIT}s)"
    local waited=0
    while ! ssh -p "$SSH_PORT" -i "$KEY" \
        -o BatchMode=yes -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null -o IdentitiesOnly=yes \
        -o ConnectTimeout=5 -o LogLevel=ERROR \
        "$SSH_USER@127.0.0.1" true 2>/dev/null; do
      if ! qemu_running; then
        tail -20 "$QEMU_OUT" "$SERIAL_LOG" >&2 || true
        die "qemu exited before SSH came up (see $QEMU_OUT and $SERIAL_LOG)"
      fi
      if [ "$waited" -ge "$SSH_WAIT" ]; then
        die "SSH did not come up within ${SSH_WAIT}s (see $SERIAL_LOG)"
      fi
      sleep 5
      waited=$((waited + 5))
      # Show the guest's last console line every 30 s, so a long first
      # boot (TCG) is not a black box.
      if [ $((waited % 30)) -eq 0 ]; then
        printf '  [%4ds] %s\n' "$waited" "$(tail -1 "$SERIAL_LOG" 2>/dev/null | cut -c1-100)"
      fi
    done
  fi

  msg "writing inventory $INVENTORY"
  cat > "$INVENTORY" <<EOF
# Generated by tests/vm/vm.sh - do not edit.
all:
  children:
    steamify:
      hosts:
        steamify-test:
          ansible_host: 127.0.0.1
          ansible_port: $SSH_PORT
          ansible_user: $SSH_USER
          ansible_python_interpreter: /usr/bin/python3
          ansible_ssh_private_key_file: $KEY
          ansible_ssh_common_args: '-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o IdentitiesOnly=yes'
        steamify-test-root:
          ansible_host: 127.0.0.1
          ansible_port: $SSH_PORT
          ansible_user: root
          ansible_python_interpreter: /usr/bin/python3
          ansible_ssh_private_key_file: $KEY
          ansible_ssh_common_args: '-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o IdentitiesOnly=yes'
        steamify-test-nosudo:
          ansible_host: 127.0.0.1
          ansible_port: $SSH_PORT
          ansible_user: nosudo
          ansible_python_interpreter: /usr/bin/python3
          ansible_ssh_private_key_file: $KEY
          ansible_ssh_common_args: '-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o IdentitiesOnly=yes'
EOF
  # The nosudo user is created by test_preflight.yml's bootstrap play.
  msg "VM ready: ssh -p $SSH_PORT -i $KEY $SSH_USER@127.0.0.1"
}

cmd_down() {
  if qemu_running; then
    msg "stopping VM (pid $(cat "$PID_FILE"))"
    kill "$(cat "$PID_FILE")" 2>/dev/null || true
    sleep 1
  fi
  if [ -f "$PID_FILE" ]; then
    kill -0 "$(cat "$PID_FILE")" 2>/dev/null && \
      pkill -f "overlay.qcow2" 2>/dev/null || true
  fi
  msg "deleting overlay and generated files (base image is kept)"
  rm -f "$OVERLAY" "$SEED" "$SERIAL_LOG" "$QEMU_OUT" "$PID_FILE" "$INVENTORY"
}

cmd_status() {
  if qemu_running; then
    echo "steamify-test: running (pid $(cat "$PID_FILE"), ssh on 127.0.0.1:$SSH_PORT)"
  else
    echo "steamify-test: not running"
    exit 1
  fi
}

cmd_ssh() {
  exec ssh -p "$SSH_PORT" -i "$KEY" \
    -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o IdentitiesOnly=yes \
    "$SSH_USER@127.0.0.1"
}

cmd_clean() {
  msg "deleting tests/vm/tmp/ including the cached base image"
  rm -rf "$TMP"
}

CMD="${1:-}"
[ -n "$CMD" ] || usage
case "$CMD" in
  up|down|status|ssh|clean) "cmd_$CMD" ;;
  *) usage ;;
esac
