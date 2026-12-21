#!/bin/bash

set -euo pipefail

if [ -n "${WSL_DISTRO_NAME:-}" ] || grep -qi microsoft /proc/version 2> /dev/null; then
    echo "WSL detected, refusing to run"
    exit 1
fi

if [ -x "$(command -v dnf)" ]; then
  echo "init dnf module"
  dnf -y install epel-release
  # check-update exits 100 when updates are available
  dnf -y check-update || true
  dnf -y update
  # init-access.sh needs sudo (sudo -u, /etc/sudoers.d), and minimal
  # images can ship without it
  dnf -y install sudo
  dnf -y install jq
  # the EL10 jq build prints "jq-" without a number, so fall back to the
  # package version; "jq-1.7.1" is reduced to "1.7.1"
  jq_version="$(jq --version 2> /dev/null || true)"
  case "$jq_version" in
    *[0-9]*) ;;
    *) jq_version="$(rpm -q --qf '%{VERSION}' jq 2> /dev/null || echo unknown)" ;;
  esac
  echo "jq version ${jq_version#jq-} is installed"
  # Get the operating system name and version
  os_name=$(. /etc/os-release && echo "$NAME")
  os_major_version=$(. /etc/os-release && echo "${VERSION_ID%%.*}")

  dnf -y install bind-utils
  dnf -y install telnet net-tools htop nload

  # AlmaLinux 9+ has s-nail instead of mailx
  if [[ "$os_name" == "AlmaLinux" && "$os_major_version" -ge 9 ]]; then
    dnf -y install postfix s-nail
  elif [[ "$os_name" == "AlmaLinux" && "$os_major_version" == "8" ]]; then
    dnf -y install postfix mailx
  else
    dnf -y install postfix
  fi
else
  echo "dnf not found, skipping dnf module"
  exit 254
fi