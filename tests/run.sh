#!/bin/bash
# Runs the bats tests inside a bubblewrap sandbox so that the host's real
# configuration files are not visible at all: /etc, /opt (where the hardware
# report is written) and /var (postfix directories) are empty tmpfs mounts, there is
# no network, no home directory and the repository is mounted read-only.
#
#   tests/run.sh [bats arguments]      (default: tests/)
#
# The tests refuse to run outside this sandbox.

set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if ! command -v bwrap > /dev/null; then
    echo "bwrap not found: install bubblewrap" >&2
    exit 1
fi
if ! bats_bin="$(readlink -f "$(command -v bats)")"; then
    echo "bats not found" >&2
    exit 1
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# the module's WSL guard reads /proc/version; present a plain Linux one so the
# tests also run on WSL (the guard itself is tested via WSL_DISTRO_NAME)
echo "Linux version 6.8.0-generic (buildd@localhost) #1 SMP" > "$tmp/proc-version"

args=(
    --unshare-all --die-with-parent --clearenv
    --ro-bind /usr /usr
    --symlink usr/bin /bin --symlink usr/sbin /sbin
    --symlink usr/lib /lib --symlink usr/lib64 /lib64
    --proc /proc --dev /dev
    --ro-bind "$tmp/proc-version" /proc/version
    --tmpfs /tmp --tmpfs /etc --tmpfs /opt --tmpfs /var
    --ro-bind "$repo" /repo --chdir /repo
    --setenv PATH /usr/local/bin:/usr/bin:/bin
    --setenv HOME /tmp --setenv SANDBOXED 1
)

# Debian/Ubuntu tools such as awk are symlinks into /etc/alternatives; it only
# holds links to binaries, no configuration
if [ -d /etc/alternatives ]; then
    args+=(--ro-bind /etc/alternatives /etc/alternatives)
fi

# bats installed outside /usr (e.g. unpacked from a package) is bound in
prefix="${bats_bin%/bin/bats}"
if [ "$prefix" != "/usr" ] && [ "$prefix" != "$bats_bin" ]; then
    args+=(--ro-bind "$prefix" /opt/bats)
    bats_bin=/opt/bats/bin/bats
else
    bats_bin=bats
fi

[ "$#" -gt 0 ] || set -- tests
exec bwrap "${args[@]}" "$bats_bin" "$@"
