#!/bin/bash

# Sets the host's FQDN, chassis type and /etc/hosts entries.
#
# The FQDN comes from the FQDN environment variable, or from the current
# static hostname when that already contains a dot. Without either, the
# module is skipped (exit 254): a domain is never guessed.
#
# Exit codes: 0 applied or already correct, 254 nothing to apply (no FQDN, or
# no systemd hostnamectl), 1 invalid FQDN or failure.

set -euo pipefail

if [ -n "${WSL_DISTRO_NAME:-}" ] || grep -qi microsoft /proc/version 2> /dev/null; then
    echo "WSL detected, refusing to run"
    exit 1
fi

if [ ! -x "$(command -v hostnamectl)" ]; then
    echo "hostnamectl not found (systemd required), hostname configuration skipped"
    exit 254
fi

# hostnamectl --static prints nothing when no static hostname is set
current="$(hostnamectl --static 2> /dev/null || true)"

if [ -n "${FQDN:-}" ]; then
    fqdn="$FQDN"
    echo "using FQDN=${fqdn} from the environment"
elif [[ "$current" == *.* ]]; then
    fqdn="$current"
    echo "using the static hostname ${fqdn} as the FQDN"
else
    echo "WARNING: FQDN is not set and the static hostname '${current}' is not fully qualified, hostname configuration skipped" >&2
    exit 254
fi

# lowercase RFC 1123 labels (1-63 chars, no leading/trailing hyphen), at
# least one dot, at most 253 characters, no trailing dot
label='[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?'
if [ "${#fqdn}" -gt 253 ] || ! [[ "$fqdn" =~ ^${label}(\.${label})+$ ]]; then
    echo "ERROR: invalid FQDN '${fqdn}': expected lowercase RFC 1123 labels with at least one dot (at most 253 characters)" >&2
    exit 1
fi
short="${fqdn%%.*}"

# the standard loopback aliases of /etc/hosts; they are never removed from
# loopback lines, so a host may not use one as its name either
reserved="localhost localhost.localdomain localhost4 localhost4.localdomain4 localhost6 localhost6.localdomain6 ip6-localhost ip6-loopback ip6-localnet ip6-mcastprefix ip6-allnodes ip6-allrouters ip6-allhosts"
for name in $reserved; do
    if [ "$fqdn" = "$name" ] || [ "$short" = "$name" ]; then
        echo "ERROR: invalid FQDN '${fqdn}': '${name}' is a reserved loopback alias" >&2
        exit 1
    fi
done

# --- hostname ---------------------------------------------------------------
if [ "$current" != "$fqdn" ]; then
    echo "setting the hostname to ${fqdn} (was '${current}')"
    hostnamectl set-hostname "$fqdn"
else
    echo "hostname is already ${fqdn}"
fi

# --- keep it across reboots on images that run distribution cloud-init ------
cloud_cfg=/etc/cloud/cloud.cfg.d/99-bluestar-hostname.cfg
manage_hosts_cloud=""
if [ -d /etc/cloud ]; then
    # distribution cloud-init regenerates /etc/hosts from a template on every
    # boot when manage_etc_hosts is enabled (true or template)
    if [ -n "$(grep -rhE '^[[:space:]]*manage_etc_hosts:[[:space:]]*(true|template)' \
        --exclude="$(basename "$cloud_cfg")" /etc/cloud/cloud.cfg /etc/cloud/cloud.cfg.d 2> /dev/null || true)" ]; then
        manage_hosts_cloud=1
        echo "WARNING: cloud-init has manage_etc_hosts enabled and would regenerate /etc/hosts on boot; setting it to false in ${cloud_cfg}" >&2
    fi
    cfg_new="$(mktemp)"
    {
        echo "# managed by bluestar/cloud-init (modules/init-hostname.sh)"
        echo "preserve_hostname: true"
        [ -z "$manage_hosts_cloud" ] || echo "manage_etc_hosts: false"
    } > "$cfg_new"
    mkdir -p "$(dirname "$cloud_cfg")"
    if cmp -s "$cfg_new" "$cloud_cfg" 2> /dev/null; then
        echo "${cloud_cfg} already up to date"
    else
        cat "$cfg_new" > "$cloud_cfg"
        echo "wrote ${cloud_cfg}"
    fi
    rm -f "$cfg_new"
fi

# --- chassis ----------------------------------------------------------------
if [ ! -x "$(command -v systemd-detect-virt)" ]; then
    echo "systemd-detect-virt not found, chassis left unchanged"
elif systemd-detect-virt --container > /dev/null 2>&1; then
    echo "running in a container, chassis left unchanged"
else
    if [ "$(systemd-detect-virt || true)" = "none" ]; then
        chassis=server
    else
        chassis=vm
    fi
    current_chassis="$(hostnamectl status 2> /dev/null | awk '/Chassis:/ { print $2 }' || true)"
    if [ "$current_chassis" != "$chassis" ]; then
        echo "setting the chassis to ${chassis} (was '${current_chassis}')"
        hostnamectl set-chassis "$chassis"
    else
        echo "chassis is already ${chassis}"
    fi
fi

# --- /etc/hosts -------------------------------------------------------------
# primary source addresses from the routing table; private addresses (NAT) are
# fine. IPv6 is optional.
route_src() {
    ip "$1" route get "$2" 2> /dev/null | sed -n 's/.* src \([^ ]*\).*/\1/p' | head -n 1
}
# /etc/hosts may be a symlink; writing through it is fine when the target is a
# regular, writable file on persistent storage. Otherwise the change would be
# lost on reboot or land somewhere unexpected, so leave the file alone.
hosts_usable() {
    local target
    [ -L "$1" ] || return 0
    target="$(readlink -f "$1" || true)"
    echo "${1} is a symlink to ${target:-nowhere}"
    case "$target" in
        "" | /run/* | /proc/* | /tmp/* | /dev/shm/*)
            echo "WARNING: ${1} points to a missing or non-persistent location, left unchanged" >&2
            return 1
            ;;
    esac
    if [ ! -f "$target" ] || [ ! -w "$target" ]; then
        echo "WARNING: ${1} points to ${target}, which is not a writable regular file, left unchanged" >&2
        return 1
    fi
}

ip4=""
ip6=""
if [ -x "$(command -v ip)" ]; then
    ip4="$(route_src -4 1.1.1.1 || true)"
    ip6="$(route_src -6 2606:4700:4700::1111 || true)"
    case "$ip6" in fe80:* | ::1) ip6="" ;; esac
fi
if [ -z "$ip4" ] && [ -z "$ip6" ]; then
    echo "WARNING: no primary address found in the routing table, /etc/hosts left unchanged" >&2
elif ! hosts_usable /etc/hosts; then
    : # warned above, nothing to change
else
    hosts=/etc/hosts
    [ -e "$hosts" ] || touch "$hosts"
    wanted=""
    [ -z "$ip4" ] || wanted="${ip4} ${fqdn} ${short}"
    [ -z "$ip6" ] || wanted="${wanted:+${wanted}$'\n'}${ip6} ${fqdn} ${short}"
    new_hosts="$(mktemp)"
    trap 'rm -f "$new_hosts"' EXIT
    # keep comments and blank lines; a line that is already one of the wanted
    # lines stays where it is; on every other line the new and the old host
    # names (FQDN and short) are removed, so loopback lines keep their address
    # and their other aliases but no longer map the host to 127.x or ::1, and
    # a line left without names is dropped. The standard loopback aliases are
    # never removed, even when the old hostname was "localhost". Missing wanted
    # lines are appended.
    WANTED="$wanted" FQDN_="$fqdn" SHORT="$short" OLD="$current" RESERVED="$reserved" awk '
        BEGIN {
            n = split(ENVIRON["WANTED"], w, "\n")
            for (i = 1; i <= n; i++) want[w[i]] = 1
            old = ENVIRON["OLD"]; oldshort = old; sub(/\..*/, "", oldshort)
            m = split(ENVIRON["RESERVED"], r, " ")
            for (i = 1; i <= m; i++) reserved[r[i]] = 1
            drop[ENVIRON["FQDN_"]] = 1; drop[ENVIRON["SHORT"]] = 1
            if (old != "") { drop[old] = 1; drop[oldshort] = 1 }
        }
        function norm(s) { gsub(/[ \t]+/, " ", s); sub(/^ /, "", s); sub(/ $/, "", s); return s }
        /^[ \t]*(#|$)/ { print; next }
        {
            line = norm($0); ip = $1
            if ((line in want) && !(line in done)) { done[line] = 1; print; next }
            out = ip; kept = 0; removed = 0
            for (i = 2; i <= NF; i++) {
                if ($i ~ /^#/) { for (j = i; j <= NF; j++) out = out " " $j; break }
                if (($i in drop) && !($i in reserved)) { removed = 1; continue }
                out = out " " $i; kept++
            }
            if (kept > 0 || !removed) print out
        }
        END { for (i = 1; i <= n; i++) if (!(w[i] in done)) print w[i] }
    ' "$hosts" > "$new_hosts"
    if cmp -s "$new_hosts" "$hosts"; then
        echo "${hosts} already up to date"
    else
        [ -e "$hosts.bak" ] || cp -p "$hosts" "$hosts.bak"
        # write in place to keep ownership, permissions and SELinux context
        cat "$new_hosts" > "$hosts"
        echo "updated ${hosts} (backup in ${hosts}.bak)"
    fi
fi

# --- result -----------------------------------------------------------------
echo
hostnamectl status || true
echo
echo "managed /etc/hosts lines:"
grep -F -w -e "$fqdn" /etc/hosts || true
