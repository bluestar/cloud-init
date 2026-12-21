#!/bin/bash

set -euo pipefail

if [ -n "${WSL_DISTRO_NAME:-}" ] || grep -qi microsoft /proc/version 2> /dev/null; then
    echo "WSL detected, refusing to run"
    exit 1
fi

if [ -x "$(command -v zypper)" ]; then
  echo "init zypper module"
  # init-access.sh needs sudo (sudo -u, /etc/sudoers.d), and minimal
  # images can ship without it
  zypper --non-interactive install sudo
  zypper --non-interactive install jq
else
  echo "zypper not found, skipping zypper module"
  exit 254
fi