#!/bin/bash

# Checks the SMART health of every disk on physical servers: installs and
# enables smartmontools (smartd mails root when a disk degrades), prints a
# per-disk table plus warnings and writes the same data to
# /opt/cloud-init/hardware.json.
#
# Exit codes: 0 all disks healthy (warnings allowed), 254 virtual machine or
# container, 1 a disk is failing, smartmontools cannot be installed or jq is
# missing (init-dnf/apt/yum/zypper install it).

set -euo pipefail

if [ -n "${WSL_DISTRO_NAME:-}" ] || grep -qi microsoft /proc/version 2> /dev/null; then
    echo "WSL detected, refusing to run"
    exit 1
fi

# thresholds for warnings
max_power_on_hours=40000
max_nvme_percentage_used=80

report=/opt/cloud-init/hardware.json

# systemd-detect-virt prints "none" on bare metal and exits 1; anything else
# is a VM or a container. Without it (minimal container images, hosts without
# systemd) we cannot tell, and smartd needs systemd anyway, so skip.
if [ ! -x "$(command -v systemd-detect-virt)" ]; then
    echo "systemd-detect-virt not found, cannot confirm physical hardware, disk checks skipped"
    exit 254
fi
virt="$(systemd-detect-virt || true)"
if [ "$virt" != "none" ]; then
    echo "virtualisation detected (${virt}), disk checks skipped"
    exit 254
fi

echo "init hardware module"

if [ ! -x "$(command -v smartctl)" ]; then
    echo "installing smartmontools"
    if [ -x "$(command -v dnf)" ]; then
        dnf -y install smartmontools
    elif [ -x "$(command -v yum)" ]; then
        yum -y install smartmontools
    elif [ -x "$(command -v apt-get)" ]; then
        DEBIAN_FRONTEND=noninteractive apt-get -y install smartmontools
    elif [ -x "$(command -v zypper)" ]; then
        zypper --non-interactive install smartmontools
    else
        echo "ERROR: no supported package manager to install smartmontools" >&2
        exit 1
    fi
fi
if [ ! -x "$(command -v smartctl)" ]; then
    echo "ERROR: smartctl is still missing after installing smartmontools" >&2
    exit 1
fi
if [ ! -x "$(command -v jq)" ]; then
    echo "ERROR: jq is required (installed by the package manager modules)" >&2
    exit 1
fi

# the service is called smartd on RHEL/SUSE and smartmontools on Debian/Ubuntu
# (smartd is only an alias there and cannot be enabled by that name); smartd
# exits when it finds nothing to monitor, which is not a reason to fail
if ! systemctl enable --now smartd 2> /dev/null && ! systemctl enable --now smartmontools; then
    echo "WARNING: could not enable and start the smartd service" >&2
fi

# jq program: one object per disk from `smartctl -j -H -i -A`
# shellcheck disable=SC2016 # $max_* are jq variables
disk_filter='
  def attr($id): [.ata_smart_attributes.table[]? | select(.id == $id) | .raw.value][0];
  (.nvme_smart_health_information_log // {}) as $nvme
  | {
      device: .device.name,
      model: (.model_name // .scsi_model_name),
      serial: .serial_number,
      capacity_bytes: .user_capacity.bytes,
      interface: .device.protocol,
      healthy: .smart_status.passed,
      power_on_hours: (.power_on_time.hours // attr(9)),
      power_cycles: (.power_cycle_count // attr(12)),
      reallocated_sectors: attr(5),
      pending_sectors: attr(197),
      uncorrectable_sectors: attr(198),
      nvme_percentage_used: $nvme.percentage_used,
      nvme_media_errors: $nvme.media_errors,
      nvme_critical_warning: $nvme.critical_warning
    }
  | . + {
      failures: [
        (select(.healthy == false) | "overall SMART health check failed"),
        (select((.nvme_critical_warning // 0) != 0) | "NVMe critical_warning is \(.nvme_critical_warning)")
      ],
      warnings: [
        (select((.reallocated_sectors // 0) > 0) | "\(.reallocated_sectors) reallocated sectors"),
        (select((.pending_sectors // 0) > 0) | "\(.pending_sectors) pending sectors"),
        (select((.uncorrectable_sectors // 0) > 0) | "\(.uncorrectable_sectors) offline uncorrectable sectors"),
        (select((.nvme_percentage_used // 0) >= $max_used) | "NVMe wear \(.nvme_percentage_used)% used"),
        (select((.power_on_hours // 0) > $max_hours) | "\(.power_on_hours) power-on hours")
      ]
    }'

disks="[]"
while IFS=$'\t' read -r dev type; do
    [ -n "$dev" ] || continue
    echo "checking ${dev} (${type})"
    # smartctl's exit status is a bit mask that is non-zero for many harmless
    # reasons, so judge by the JSON instead
    out="$(smartctl -j -H -i -A -d "$type" "$dev" 2> /dev/null || true)"
    if disk="$(jq -ce --argjson max_used "$max_nvme_percentage_used" --argjson max_hours "$max_power_on_hours" \
        "$disk_filter" <<< "$out" 2> /dev/null)" && [ -n "$disk" ]; then
        disks="$(jq -c --argjson d "$disk" '. + [$d]' <<< "$disks")"
    else
        disks="$(jq -c --arg dev "$dev" '. + [{device: $dev, failures: [], warnings: ["could not read SMART data"]}]' <<< "$disks")"
    fi
done < <(smartctl --scan-open -j 2> /dev/null | jq -r '.devices[]? | [.name, .type] | @tsv' || true)

# SATA link speeds, e.g. "ata1: SATA link up 6.0 Gbps (SStatus 133 SControl 300)"
links="[]"
while read -r ata speed; do
    [ -n "$ata" ] || continue
    links="$(jq -c --arg ata "$ata" --arg speed "$speed" '. + [{port: $ata, gbps: ($speed | tonumber)}]' <<< "$links")"
done < <(dmesg 2> /dev/null | sed -n 's/^.*\(ata[0-9]*\): SATA link up \([0-9.]*\) Gbps.*$/\1 \2/p' || true)

mkdir -p "$(dirname "$report")"
jq -n --argjson disks "$disks" --argjson links "$links" '
    {
      disks: $disks,
      sata_links: $links,
      warnings: ([$links[] | select(.gbps < 6.0) | "SATA link \(.port) runs at \(.gbps) Gbps"]
                 + [$disks[] | .device as $d | .warnings[] | "\($d): \(.)"]),
      failures: [$disks[] | .device as $d | .failures[] | "\($d): \(.)"]
    }' > "$report.tmp"
chmod 0644 "$report.tmp"
mv -f "$report.tmp" "$report"

# readable report
echo
printf '%-14s %-28s %-18s %-9s %-8s %-9s %-7s %s\n' DEVICE MODEL SERIAL SIZE IFACE HEALTH HOURS CYCLES
jq -r '.disks[] | [.device, (.model // "-"), (.serial // "-"),
        (if .capacity_bytes then "\(.capacity_bytes / 1e9 | floor)GB" else "-" end),
        (.interface // "-"),
        (if .healthy == true then "PASSED" elif .healthy == false then "FAILED" else "unknown" end),
        (.power_on_hours // "-" | tostring), (.power_cycles // "-" | tostring)] | @tsv' "$report" |
    while IFS=$'\t' read -r dev model serial size iface health hours cycles; do
        printf '%-14s %-28.28s %-18.18s %-9s %-8s %-9s %-7s %s\n' "$dev" "$model" "$serial" "$size" "$iface" "$health" "$hours" "$cycles"
    done
if [ "$(jq '.disks | length' "$report")" -eq 0 ]; then
    echo "no disks found by smartctl --scan-open"
fi
jq -r '.sata_links[] | "SATA link \(.port): \(.gbps) Gbps"' "$report"

echo
if [ "$(jq '.warnings | length' "$report")" -gt 0 ]; then
    echo "WARNINGS:"
    jq -r '.warnings[] | "  - \(.)"' "$report"
else
    echo "no warnings"
fi
if [ "$(jq '.failures | length' "$report")" -gt 0 ]; then
    echo "FAILURES:" >&2
    jq -r '.failures[] | "  - \(.)"' "$report" >&2
    exit 1
fi
echo "report written to ${report}"
