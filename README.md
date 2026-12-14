# ansible-role-steamify-cachyos

An Ansible role by **LoreleiAurora** that runs the
[steamify-cachyos](https://github.com/theupriser/steamify-cachyos)
wizard (by **theupriser**) on a host: downloads the newest released
`steamify.sh` bundle and runs it non-interactively (`--defaults`), with
the feature selection and boot mode coming from role variables. All
conversion logic stays in the wizard: this role only fetches it,
pre-checks the ground, and runs it.

Galaxy name: `LoreleiAurora.steamify_cachyos` (the repository is
`ansible-role-steamify-cachyos`; the import pins the role name, since
Galaxy derives it from the repo name and only `ansible-role-` is
trimmed there, and the namespace comes from the GitHub login's
casing).

## Requirements

- CachyOS (Arch family), KDE Plasma 6.
- The connecting user (`ansible_user`) is the user Steamify should
  configure: the wizard refuses to configure another user and uses
  `$HOME` of whoever invokes it.
- **Passwordless sudo** for that user (`NOPASSWD`): the wizard runs
  per-command sudo with `--noconfirm`, and `--defaults` assumes it. The
  preflight fails early with a hint when it would prompt.
- Facts gathered (`gather_facts: true`); the run itself needs no
  `become` (it happens to be root-only at reboot, where the role uses it).

## Role variables

| Variable | Default | Meaning |
| --- | --- | --- |
| `steamify_cachyos_options` | `null` | Feature ids for `--options` (these on, rest off; a set item brings its parent). `null` = `--defaults`. |
| `steamify_cachyos_boot` | `null` | `gamescope` or `desktop` (`desktop` only with `gaming`; the wizard enforces it). |
| `steamify_cachyos_reboot` | `false` | Reboot after the run, but only when the wizard changed session config. |
| `steamify_cachyos_preflight` | `true` | Run the preflight checks (below). |
| `steamify_cachyos_min_free_gb` | `8` | Warn when `/` has less free space (headers + DKMS builds are big). |
| `steamify_cachyos_timeout` | `7200` | Upper bound for one run, seconds. |
| `steamify_cachyos_script_url` | latest release | Where to fetch the bundle from. Pin to a version tag URL for reproducible runs. |
| `steamify_cachyos_script_path` | `~/.cache/steamify/steamify.sh` | Where the bundle lands on the target. |

## Preflight checks

Hard fail (run would break mid-way or hang): CachyOS only; not running as
root; passwordless sudo; pacman not already locked; enabled display
manager is plasmalogin, not another one (only when the conversion is part
of the run).

Warn only (the wizard handles it, you want to know): Steam running;
low disk space; `kwriteconfig6` missing; an existing conversion
(that makes this a re-apply/update run).

## Local and remote hosts

The role is connection-agnostic: every task that touches the wizard, its
markers or preflight probes runs `become: false` as the connecting user;
only the optional reboot uses `become`. Facts (`gather_facts: true`)
decide which user the wizard configures: `ansible_user_id`: so both
modes behave identically.

Local (configure the machine the playbook runs on):

```ini
# inventory/hosts.yml: or -i localhost,
[steamify]
localhost ansible_connection=local ansible_python_interpreter=/usr/bin/python3
```

```sh
ansible-playbook -i inventory site.yml
```

Run it as the desktop user, not root (the preflight fails on root). The
same passwordless-sudo rule applies locally: `sudo -n true` must work,
because the wizard needs NOPASSWD sudo for pacman.

Remote (SSH):

```ini
[steamify]
deck ansible_host=192.168.1.50 ansible_user=lorelei
```

```sh
ansible-playbook -i inventory site.yml
```

Caveats:

- `become: true` at play level is fine: the role pins `become: false` on
  every user-level task, and the preflight's sudo probe runs unprivileged
  so it really tests the user's NOPASSWD sudo.
- `-e steamify_cachyos_reboot=true` reboots whichever host is in the play,
  including the machine you are running `ansible-playbook` on. Keep the
  default `false` for local runs unless you intend to reboot.
- The wizard needs no graphical session: `--defaults` works over SSH and
  in the installer, where Plasma isn't running yet.

## Testing

The role ships a full test suite that runs against a disposable CachyOS
QEMU VM: the CachyOS Server-Edition cloud image (cloud-init, `cachyos`
user with passwordless sudo, BIOS boot, auto-resize) with a
copy-on-write overlay per run, so every run starts from a pristine VM
and the base image is downloaded once (~520 MiB, cached in
`tests/vm/tmp/`).

```sh
make test           # preflight checks + role logic (stub wizard), ~10 min
make test-wizard    # + real-wizard smoke test: full conversion, 30-60 min
make vm-ssh         # poke around the running VM
make vm-down        # take the VM down early
make clean          # also delete the cached base image
```

Two layers:

- **Stub tests** (`make test`): the role's own logic is exercised with a
  wizard double (`tests/fixtures/stub-steamify.sh`, installed via the
  role's normal `file://` download path). Covers every preflight
  check's refuse-case with its exact message, the happy path, the
  warn-only path, argument building (`--defaults`/`--options`/`--boot`),
  restart detection (marker mtimes, `VARIANT_ID`, output fallback),
  reboot gating and failure propagation.
- **Wizard smoke** (`make test-wizard`): the real released bundle doing
  the real conversion. It installs Plasma and `plasma-login-manager` on
  the server image first (the server edition ships no desktop; the
  wizard targets a Plasma installation, so this mirrors what the
  Steamify ISO provides), then runs the role twice (convert + update
  path) and verifies the conversion marker. The stub tests need no
  desktop; the server image being desktop-less is a feature there (the
  warn-only cases fire for real).

`run.sh` leaves the VM running after a failure (with the SSH command
printed); delete it with `tests/vm/vm.sh down`.

### QEMU on each host OS

macOS (HVF), Linux (KVM, TCG fallback) and Windows (WHPX, TCG fallback)
all work: `tests/vm/vm.sh` picks the accelerator itself. Requirements:
`qemu-system-x86_64` + `qemu-img` (brew/apt/choco/MSYS2), an ISO tool
for the cloud-init seed (`cloud-localds`, `xorriso`, `genisoimage`,
`mkisofs`, or `hdiutil` on macOS; MSYS2's `pacman -S xorriso` covers
Windows), `ssh`, `curl`, `sha256sum`.

### CI

`.github/workflows/test.yml` runs three jobs:

1. `lint`: `ansible-lint --profile production` plus `--syntax-check` of
   the test books; gates everything.
2. `stub-tests`: QEMU VM + the stub suite on every push/PR (fails fast
   with a clear message if the runner has no `/dev/kvm`; VM serial
   console logs upload as artifacts on failure). `wizard-smoke` was
   removed for now: hosted runners come without nested virtualization,
   so the real-bundle smoke test runs locally via `make test-wizard`
   and the CI job comes back when there is a runner with KVM
   (self-hosted or third-party).

## Versioning and releases

Changesets flow (`.changeset/README.md` has the details): every
user-visible change ships a `.changeset/<name>.md` file with a semver
`type` and a changelog line. Merging such PRs to `main` makes the
`release` workflow open a Release PR that computes the next version
from the newest `v*` tag and consumes the pending changesets into
`CHANGELOG.md`. Merging the Release PR tags `v<version>`, cuts the
GitHub release and imports the role to Ansible Galaxy (roles version
from their git tags).

For the Galaxy import, the workflow needs the `GALAXY_TOKEN` secret (an
API token minted in the Galaxy UI under Collections > API token; the
namespace and role auto-create from the GitHub login and repo name).

## Example playbook

```yaml
- hosts: steamify
  gather_facts: true
  roles:
    - role: LoreleiAurora.steamify_cachyos
      vars:
        steamify_cachyos_options: [gaming, vapor_theme, single_user, shortcut, update_notifier]
        steamify_cachyos_boot: gamescope
        steamify_cachyos_reboot: true
```

Leave `steamify_cachyos_options` unset to apply the menu's preselection.

The feature ids are the menu rows of the bash wizard (`COMPONENTS` in
steamify-cachyos `lib/menu.sh`): `gaming`, `machine` (Steam Machine
hardware: power-off fix, Wi-Fi firmware, wake-on-LAN/WLAN, BIOS update),
`vapor_theme`, `single_user`, `shortcut`, `update_notifier`,
`controllers`, `vram_booster`, plus sub-options such as `boot`,
`steam_silent`, `deck_glyphs`, `cecaudio`, `launcher`, `steamgame`.

## How it runs

1. Preflight (above).
2. Download `steamify.sh` from the latest GitHub release to
   `~/.cache/steamify/steamify.sh` (0755).
3. Run `steamify.sh --defaults [--options ...] [--boot ...]` as the
   connecting user, no `become`, up to `steamify_cachyos_timeout` seconds (async
   poll every 30 s: first runs build kernel modules).
4. Show the last lines of the output.
5. Decide whether the run changed session config. Independent of the
   wizard's output wording: the conversion markers' mtimes
   (`~/.config/plasmalogin.conf.d/10-gamescope-autologin.conf`,
   `~/.local/state/steamify`, `steamify_cachyos_marker_paths`) and os-release's
   `VARIANT_ID` are compared before and after the run; the wizard's own
   output mentioning "restart" is only a last signal.
6. Reboot (when `steamify_cachyos_reboot`) or print a restart notice.

Idempotency: the wizard detects each feature's status from the system and
only applies what is missing, so repeated runs are safe. They also pick
up its updates (new versions re-apply changed features).
