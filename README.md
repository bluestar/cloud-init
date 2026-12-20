# cloud-init

Shell scripts for bootstrapping a new Linux host with the baseline tools and
access configuration used by Blue Star London.

This repository is not a replacement for distribution `cloud-init`. It is a
small, opinionated bootstrap toolkit that can be run on a newly provisioned
server to install common packages, prepare SSH access, configure Python and
timezone settings, and enable local mail forwarding.

## What It Does

The main bootstrap flow is:

1. Create `/opt/cloud-init`.
2. Download the latest module scripts from this repository.
3. Run each module as `root`.
4. Print an execution summary per module: a green tick for success, a red
   cross for failure, or a neutral circle for modules that had nothing to do
   on this system (for example `init-apt.sh` on AlmaLinux).

The modules currently perform these tasks:

| Module | Purpose |
| --- | --- |
| `modules/init-hostname.sh` | Runs first. Sets the FQDN from the `FQDN` variable (or an already fully qualified static hostname), sets the chassis (`server`/`vm`), keeps the name across reboots on images running distribution cloud-init, and maintains the host's `/etc/hosts` lines (see [Hostname](#hostname)). Skipped when there is no FQDN. |
| `modules/init-yum.sh` | Initializes hosts with `yum`: installs EPEL, updates packages, and installs common tools plus postfix/mail packages. |
| `modules/init-dnf.sh` | Initializes hosts with `dnf`: installs EPEL, updates packages, installs common tools, and handles AlmaLinux mail package differences. |
| `modules/init-apt.sh` | Initializes hosts with `apt`: refreshes package lists, installs common diagnostic and administration tools, and installs postfix/mailutils (preseeded for local-only delivery). |
| `modules/init-zypper.sh` | Initializes hosts with `zypper`: installs `jq`. |
| `modules/init-ssh.sh` | Reviews SSH host keys, creates RSA and Ed25519 host keys when missing, removes DSA/ECDSA host keys, reloads `sshd` when host keys changed, creates a root Ed25519 client key when missing, and verifies the root key loads into a temporary `ssh-agent`. |
| `modules/init-python.sh` | Installs Python packages appropriate to the detected package manager and installs `pip` from the distro packages, falling back to the PyPA bootstrap script. |
| `modules/init-timezone.sh` | Uses `ipgeolocation.io` and `jq` to detect timezone by public IP and points `/etc/localtime` at the matching zoneinfo file. Requires an API key via the `IPGEOLOCATION_API_KEY` environment variable or an interactive prompt; without a key the module reports itself as skipped. |
| `modules/init-hardware.sh` | On physical servers only (skipped on VMs and containers): installs and enables `smartmontools`, checks the SMART health of every disk, prints a table with warnings and writes `/opt/cloud-init/hardware.json` (see [Hardware check](#hardware-check)). |
| `modules/init-access.sh` | Creates/configures the `mikhail` user, adds SSH authorized keys, creates user SSH keys, updates sudo access, and optionally restricts/allows SSH access from `oclondon5.bluestar.cloud`. |
| `modules/init-postfix.sh` | Verifies Postfix `daemon_directory`, sets `myhostname` to the host FQDN (keeping `mydestination` and Debian's `/etc/mailname` in sync), forwards root mail to `ROOT_EMAIL` (default derived from the hostname, see [Root mail forwarding](#root-mail-forwarding)), rebuilds aliases, and enables/reloads Postfix. |

There is also `test-email.sh`, which sends a test email to the local `root`
mailbox using the `mail` command.

## Supported Systems

The scripts are written for Linux distributions that use one of these package
managers:

- `yum`
- `dnf`
- `apt`
- `zypper`

The package modules are guarded by package-manager detection, so modules for
unavailable package managers should simply skip themselves. The access, SSH,
timezone, Python, and postfix modules are more system-wide and should be
reviewed before running on a new distribution.

## Requirements

- Run as `root`.
- Not supported on WSL/WSL2: all scripts detect WSL and refuse to run, so a
  development environment cannot be reconfigured by accident.
- `curl` must be available for the bootstrap scripts.
- Internet access is required to download modules, package updates, Python
  bootstrap scripts, and timezone data.
- The package manager configured on the host must be able to install packages
  non-interactively.
- `systemctl` is expected for postfix/firewalld related steps.

## Quick Start

Download and run the boot script:

```bash
curl -fsSL -o /var/tmp/cloud-boot.sh https://raw.githubusercontent.com/bluestar/cloud-init/main/cloud-boot.sh
bash /var/tmp/cloud-boot.sh
```

Or run it directly:

```bash
curl -fsSL https://raw.githubusercontent.com/bluestar/cloud-init/main/cloud-boot.sh | bash
```

Both approaches require root privileges. If you are not already root, use
`sudo`:

```bash
curl -fsSL https://raw.githubusercontent.com/bluestar/cloud-init/main/cloud-boot.sh | sudo bash
```

### Configuration

Every module inherits the environment of `cloud-boot.sh`, so the bootstrap is
configured with environment variables. All of them are optional:

| Variable | Used by | Effect |
| :--- | :--- | :--- |
| `FQDN` | `init-hostname` | Fully qualified hostname to set (for example `newhost1.bluestar.cloud`). Without it, a hostname that is already fully qualified is kept, and the module is skipped otherwise; a domain is never guessed. |
| `HOST_IPV6` | `init-hostname` | IPv6 address to put into `/etc/hosts`, for hosts whose inbound address differs from the outbound one, see [Hostname](#hostname). It must be a global address that the host has; otherwise the module exits 1 before changing anything. Without it the address is detected. |
| `ROOT_EMAIL` | `init-postfix` | Address (or comma-separated list) that receives root's mail. Defaults to `support@<domain>` derived from the hostname, see [Root mail forwarding](#root-mail-forwarding). |
| `IPGEOLOCATION_API_KEY` | `init-timezone` | `ipgeolocation.io` API key. Without it the module asks on the terminal (no echo) and is skipped when none is entered. |

### Recommended run

Do not put the API key on the command line (`IPGEOLOCATION_API_KEY=... bash`):
it ends up in the shell history and is visible in the process list. Read it
without echo, export it for the run and unset it afterwards:

```bash
read -rs -p 'ipgeolocation key: ' IPGEOLOCATION_API_KEY; echo
export IPGEOLOCATION_API_KEY
export FQDN=newhost1.bluestar.cloud
export ROOT_EMAIL=ops@example.com        # optional
curl -fsSL https://raw.githubusercontent.com/bluestar/cloud-init/main/cloud-boot.sh | sudo -E bash
unset IPGEOLOCATION_API_KEY FQDN HOST_IPV6 ROOT_EMAIL
```

As root, plain `| bash` is enough. `sudo -E` keeps the exported variables
(sudo drops them by default); `-E` may need to be allowed by the sudoers
policy. Short values that are not secret can also be given on the command
line, for example `... | sudo FQDN=newhost1.bluestar.cloud bash`.

## Manual Usage

Clone or copy the repository, then run the main script:

```bash
sudo bash cloud-init.sh
```

To run an individual module:

```bash
sudo bash modules/init-ssh.sh
sudo bash modules/init-access.sh
```

The main script downloads fresh copies of all modules into `/opt/cloud-init`
from the `main` branch before executing them. Local changes in a cloned
checkout are not used by `cloud-boot.sh` unless you run the local module files
directly.

## Important Side Effects

Review these before running the scripts on a production system:

- `init-hostname.sh` changes the hostname and chassis, rewrites the lines of
  `/etc/hosts` that name the host (a copy of the original is kept in
  `/etc/hosts.bak`) and, where `/etc/cloud` exists, writes
  `/etc/cloud/cloud.cfg.d/99-bluestar-hostname.cfg`.
- Package modules perform system package updates.
- `init-ssh.sh` may remove DSA/ECDSA host keys and root RSA/DSA client keys.
- `init-access.sh` clears `~mikhail/.ssh/authorized_keys` before writing the
  repository-defined keys.
- `init-access.sh` appends passwordless sudo access for `mikhail` when no
  existing sudoers entry is found.
- `init-access.sh` can modify `/etc/hosts.allow` and firewalld trusted zone
  sources for `oclondon5.bluestar.cloud`.
- `init-timezone.sh` moves the existing `/etc/localtime` to
  `/etc/localtime.bak` before creating a symlink.
- `init-python.sh` pipes the PyPA `get-pip.py` script into the installed Python
  interpreter.
- `init-hardware.sh` installs `smartmontools`, enables the `smartd` service and
  writes `/opt/cloud-init/hardware.json` (only on physical hardware).
- `init-postfix.sh` verifies `daemon_directory`, sets `myhostname` (and
  ensures `$myhostname` is covered by `mydestination`) in `/etc/postfix/main.cf`,
  updates `/etc/mailname` when `myorigin` points to it, and rewrites (or adds)
  the `root:` alias in `/etc/aliases`; the destination comes from `ROOT_EMAIL`
  or the hostname.

Because the scripts are intentionally opinionated, they are best suited for
hosts that are expected to match this operational profile.

## Root Mail Forwarding

`init-postfix.sh` forwards root's mail to the address in the `ROOT_EMAIL`
environment variable: a single address or a comma-separated list without
spaces (for example `ops@example.com,backup@example.com`).

When `ROOT_EMAIL` is not set, the default is `support@<domain>`, where
`<domain>` is the kernel hostname (`uname -n`, which must be set to the FQDN)
without its first label:
`server1.example.com` gives `support@example.com`, and `server1.eu.example.com`
gives `support@eu.example.com`. On a `*.bluestar.cloud` host that is
`support@bluestar.cloud`. If the hostname has no domain part (`server1`) or the
domain is `localdomain`, `localhost` or `(none)`, the module fails with a
message asking you to set `ROOT_EMAIL` or fix the hostname. It does so before
changing anything, and the other modules still run.

The variable is inherited by the modules, so export it or set it on the
command line. Plain `sudo` drops the environment, so pass it explicitly:

```bash
curl -fsSL https://raw.githubusercontent.com/bluestar/cloud-init/main/cloud-boot.sh | sudo ROOT_EMAIL=ops@example.com bash
sudo ROOT_EMAIL=ops@example.com bash cloud-init.sh
sudo -E bash modules/init-postfix.sh   # with ROOT_EMAIL exported
```

The module prints whether the address came from the environment or the
hostname, and the resulting `root:` line. Running it again with the same value
leaves `/etc/aliases` unchanged.

Before rebuilding aliases and starting or reloading Postfix, `init-postfix.sh`
also verifies baseline `/etc/postfix/main.cf` settings with `postconf`:

- **`daemon_directory`**: compared against Postfix's compiled-in default
  (`postconf -d -h daemon_directory`, e.g. `/usr/lib/postfix/sbin` on
  Debian/Ubuntu and `/usr/libexec/postfix` on RHEL-family hosts) and repaired if
  mismatched.
- **`myhostname` and `mydestination`**: when `uname -n` is a usable FQDN,
  `myhostname` is explicitly set to it and `$myhostname` is prepended to
  `mydestination` if the expanded `mydestination` does not already include the
  FQDN. When `myorigin` is `/etc/mailname` (Debian/Ubuntu default),
  `/etc/mailname` is updated to match. When `ROOT_EMAIL` is set explicitly on a
  host whose hostname is not an FQDN, the module warns and leaves `myhostname`
  and `mydestination` unchanged.
- **Validation and reload**: when `main.cf` or `/etc/mailname` changed, the
  module records the pending action in `/opt/cloud-init/postfix.pending`, runs
  `postfix check`, and restarts Postfix (if `daemon_directory` changed) or
  reloads it (otherwise) when already active, clearing the marker only after
  Postfix succeeds so retries after a validation or reload failure still apply
  the pending change. A second run with everything already applied makes no
  changes.

## Email Test

After postfix/mail tooling is installed, send a local test email:

```bash
sudo bash test-email.sh
```

The script sends:

- recipient: `root`
- subject: `Test email from <hostname>`
- body: current hostname and date

## Tests

Unit tests for the modules live in `tests/` and use
[bats](https://github.com/bats-core/bats-core). External commands (`postfix`,
`postconf`, `systemctl`, `newaliases`, `uname -n`, `smartctl`, `systemd-detect-virt`, `dmesg`, `hostnamectl`, `ip`)
are replaced by stubs in `tests/stubs/`; `smartctl` answers with the JSON files in
`tests/fixtures/`. `jq` must be installed.

```bash
tests/run.sh
```

The tests must run in a `bwrap` sandbox (install `bubblewrap`), which
`tests/run.sh` sets up: `/etc` and `/opt` are empty tmpfs mounts, there is no network or home
directory and the repository is read-only, so the host's real configuration is
not visible and the tests use a sandbox-local `/etc/aliases`. Running `bats
tests` directly fails on purpose. The sandbox also presents a plain Linux
`/proc/version`, so it works on WSL. GitHub Actions
(`.github/workflows/CI.yml`) runs it on Ubuntu 26.04 and on AlmaLinux 10
minimal (in a container) for every pull request.

## Hostname

`init-hostname.sh` is the first module, because later ones use the hostname.

- **FQDN**: the `FQDN` environment variable, else the current static hostname
  when it contains a dot, else the module is skipped (exit 254). The value
  must be lowercase RFC 1123 labels with at least one dot (at most 253
  characters), otherwise the module exits 1.
- **Hostname**: `hostnamectl set-hostname` when it differs. When `/etc/cloud`
  exists, `/etc/cloud/cloud.cfg.d/99-bluestar-hostname.cfg` sets
  `preserve_hostname: true`, so vendor images do not reset the name on boot.
- **Chassis**: `server` on bare metal, `vm` on virtual machines, set only when
  it differs. In a container it is left unchanged.
- **`/etc/hosts`**: one `<ip> <fqdn> <short>` line for the primary IPv4 address
  (`ip -4 route get 1.1.1.1`, `src` field) and one for the host's inbound
  global IPv6 address when there is one (see [IPv6 address](#ipv6-address)).
  Private (NAT) addresses are fine. On all
  other lines, loopback ones included, the new and the previous FQDN and short
  names are removed (a line left without names is dropped, so Debian style
  `127.0.1.1` lines for the host disappear), while the address, other aliases
  and the standard loopback aliases (`localhost`, `ip6-localhost`, ...) stay. Those aliases are rejected as host names. `/etc/hosts.bak` is written before the first change, and
  nothing is written when the file is already correct. If `/etc/hosts` is a
  symlink it is written through when the target is a writable regular file;
  a dangling link or a target under `/run`, `/proc`, `/tmp` or `/dev/shm`
  (lost on reboot) is left unchanged with a warning. When cloud-init has
  `manage_etc_hosts` enabled, the module warns and sets it to `false` in the
  same `99-bluestar-hostname.cfg`.

A second run changes nothing and exits 0.

### IPv6 address

The kernel's default source address (`ip -6 route get`) is the *outbound* one.
Some providers configure a point-to-point link network (for example
`2001:db8:0:306::2/126`, gateway `::1`) for outbound traffic next to a routed
prefix (for example `2001:db8:307::a/48`) for `AAAA` records and inbound
traffic. Writing the link address to `/etc/hosts` would be wrong, so the
address is chosen in this order, the first rule that gives a result wins:

1. **`HOST_IPV6`**, if set. It must be a global address of this host (not
   link-local, loopback, multicast or IPv4-mapped); otherwise the module
   exits 1 before it changes anything.
2. **The `AAAA` record of the FQDN**: the host's own global addresses that
   the record (read from DNS only, never from `/etc/hosts`) points to.
3. **The global addresses of the default-route interface.** Tentative,
   deprecated and privacy (temporary) addresses are skipped.
4. **The outbound source address**, when there is no other candidate.

Link-local (`fe80::/10`), loopback and other non-global addresses are never
used. Among the candidates of rule 2 or 3, addresses with a `/126` or `/127`
prefix (link networks) are deprioritised, not excluded: they are used only when
no other candidate is left, so a host whose only IPv6 address is a `/126`
still gets it. If several candidates of the same kind remain, the outbound
source address is taken when it is one of them, otherwise the first one,
and the module warns; set `HOST_IPV6` to choose explicitly. The module prints
which rule picked the address.

```bash
sudo FQDN=newhost1.bluestar.cloud HOST_IPV6=2001:db8:307::a bash cloud-boot.sh
```

## Hardware Check

`init-hardware.sh` runs only on physical hardware: when `systemd-detect-virt`
reports anything other than `none` (VMs, containers), or is not available, the module is skipped
(exit 254) and installs nothing. Otherwise it:

- installs `smartmontools` and enables `smartd`, which mails `root` when a disk
  degrades (forwarded by `init-postfix.sh`);
- reads every disk found by `smartctl --scan-open` (SATA, SAS, NVMe) with `jq`
  and prints a table: model, serial, size, interface, health, power-on hours
  and power cycles; reallocated, pending and uncorrectable sectors (ATA) and
  wear, media errors and critical warning (NVMe) go to the report;
- summarises the `SATA link up` speeds from `dmesg`;
- writes the same data to `/opt/cloud-init/hardware.json` (mode 0644), for the
  future enrolment callback.

Warnings (shown, not failures): reallocated, pending or uncorrectable sectors,
NVMe wear of 80% or more, more than 40 000 power-on hours, a SATA link below
6.0 Gbps. The module exits 1 when a disk reports failing overall health, an
NVMe `critical_warning` is non-zero, or smartmontools cannot be installed. It
needs `jq`, which the package manager modules install, so it runs after them.

## Repository Layout

```text
.
|-- cloud-boot.sh        # Minimal downloader that fetches cloud-init.sh
|-- cloud-init.sh        # Main bootstrap script that downloads and runs modules
|-- modules/             # Individual initialization modules
|-- test-email.sh        # Local mail test helper
|-- tests/               # bats tests, command stubs and the bwrap runner
|-- LICENSE              # MIT license
`-- README.md            # Project documentation
```

## Troubleshooting

- `This script must be run as root`: rerun the command as `root` or through
  `sudo`.
- Package installation fails: check the host package manager repositories and
  network access.
- Timezone is not updated: confirm an `ipgeolocation.io` API key was provided
  (`IPGEOLOCATION_API_KEY` or the interactive prompt), `jq` is installed,
  `api.ipgeolocation.io` is reachable, and `/usr/share/zoneinfo/<timezone>`
  exists.
- Postfix steps are skipped: postfix was not installed or the `postfix` command
  is not available in `PATH`.

## License

This project is licensed under the MIT License. See [LICENSE](LICENSE).
