#!/bin/bash

# Configures Postfix baseline settings and forwards root's mail:
#
# - Verifies daemon_directory matches Postfix's compiled-in distro default
#   (e.g. /usr/lib/postfix/sbin on Debian/Ubuntu, /usr/libexec/postfix on
#   RHEL-family hosts) and fixes mismatches in main.cf.
# - Sets myhostname to the host FQDN (from uname -n), ensures mydestination
#   includes $myhostname so local root mail is delivered via /etc/aliases,
#   and keeps /etc/mailname in sync when myorigin is /etc/mailname.
# - Forwards root's mail to ROOT_EMAIL (a single address or a comma-separated
#   list). When ROOT_EMAIL is not set, support@<domain> is derived from the
#   kernel hostname (uname -n), which must be set to the FQDN:
#   serverX.domain.tld -> support@domain.tld. When the hostname has no usable
#   domain part and ROOT_EMAIL is unset, the module fails without changing
#   anything.
# - Creates /var/lib/postfix and /var/spool/postfix when missing and, on
#   SELinux hosts, restores their contexts before the service is started.

set -euo pipefail

if [ -n "${WSL_DISTRO_NAME:-}" ] || grep -qi microsoft /proc/version 2> /dev/null; then
    echo "WSL detected, refusing to run"
    exit 1
fi

if [ ! -x "$(command -v postfix)" ]; then
    echo "postfix not found, postfix configuration steps skipped"
    exit 254
fi

if [ ! -x "$(command -v postconf)" ]; then
    echo "ERROR: postconf not found; cannot verify postfix configuration" >&2
    exit 1
fi

# resolve and validate the hostname and destination before touching the system,
# so that a failed run changes nothing

# the kernel hostname (uname is always present, unlike the hostname command)
fqdn_raw="$(uname -n)"
fqdn_lower="${fqdn_raw,,}"
fqdn=""
domain=""
fqdn_valid=0

label='[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?'
if [ "${#fqdn_lower}" -le 253 ] && [[ "$fqdn_lower" =~ ^${label}(\.${label})+$ ]]; then
    candidate_domain="${fqdn_lower#*.}"
    case "$candidate_domain" in
        localdomain | *.localdomain | localhost | *.localhost | "(none)") ;;
        *)
            fqdn="$fqdn_lower"
            domain="$candidate_domain"
            fqdn_valid=1
            ;;
    esac
fi

if [ -z "${ROOT_EMAIL:-}" ]; then
    if [ "$fqdn_valid" -ne 1 ]; then
        echo "ERROR: ROOT_EMAIL is not set and hostname '${fqdn_raw}' has no usable domain; set ROOT_EMAIL or configure an FQDN" >&2
        exit 1
    fi
    root_email="support@${domain}"
    echo "ROOT_EMAIL not set, derived ${root_email} from hostname ${fqdn}"
else
    root_email="${ROOT_EMAIL}"
    echo "using ROOT_EMAIL=${root_email} from the environment"
fi

# trim surrounding whitespace
root_email="${root_email#"${root_email%%[![:space:]]*}"}"
root_email="${root_email%"${root_email##*[![:space:]]}"}"

addr_re='[A-Za-z0-9._%+-]+@[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?'
if [ -z "$root_email" ] || ! [[ "$root_email" =~ ^${addr_re}(,${addr_re})*$ ]]; then
    echo "ERROR: invalid ROOT_EMAIL '${root_email}': expected an address or a comma-separated list of addresses without spaces" >&2
    exit 1
fi

# --- main.cf checks ---------------------------------------------------------

mydest_contains() {
    LIST="$1" NEEDLE="${2,,}" awk '
        BEGIN {
            n = split(tolower(ENVIRON["LIST"]), parts, /[[:space:],]+/)
            for (i = 1; i <= n; i++) {
                if (parts[i] == ENVIRON["NEEDLE"]) exit 0
            }
            exit 1
        }
    '
}

pending_file=/opt/cloud-init/postfix.pending
main_cf_changed=0
daemon_dir_changed=0

if [ -f "$pending_file" ]; then
    pending_action=""
    IFS= read -r pending_action < "$pending_file" || true
    case "$pending_action" in
        reload)
            main_cf_changed=1
            ;;
        *)
            main_cf_changed=1
            daemon_dir_changed=1
            ;;
    esac
fi

mark_pending() {
    local action="$1"
    mkdir -p "$(dirname "$pending_file")"
    if [ "$action" = "restart" ] || [ "$daemon_dir_changed" -eq 1 ]; then
        daemon_dir_changed=1
        main_cf_changed=1
        printf 'restart\n' > "$pending_file"
    else
        main_cf_changed=1
        printf 'reload\n' > "$pending_file"
    fi
}

# verify daemon_directory matches the compiled-in distro default so a copied
# main.cf from another OS family (e.g. RHEL paths on Ubuntu) cannot break start
default_daemon_dir="$(postconf -d -h daemon_directory)"
if [ -z "$default_daemon_dir" ]; then
    echo "ERROR: could not determine Postfix default daemon_directory" >&2
    exit 1
fi
current_daemon_dir="$(postconf -h daemon_directory)"
if [ "$current_daemon_dir" != "$default_daemon_dir" ]; then
    echo "WARNING: daemon_directory is '${current_daemon_dir}', expected distro default '${default_daemon_dir}'; updating main.cf" >&2
    postconf -e "daemon_directory = ${default_daemon_dir}"
    mark_pending restart
else
    echo "daemon_directory is ${current_daemon_dir} (matches distro default)"
fi

if [ "$fqdn_valid" -eq 1 ]; then
    configured_myhostname="$(postconf -n -h myhostname)"
    if [ "${configured_myhostname,,}" != "$fqdn" ]; then
        if [ -n "$configured_myhostname" ]; then
            echo "setting myhostname to ${fqdn} (was '${configured_myhostname}')"
        else
            echo "setting myhostname to ${fqdn} (was unset)"
        fi
        postconf -e "myhostname = ${fqdn}"
        mark_pending reload
    else
        echo "myhostname is already ${fqdn}"
    fi

    expanded_mydest="$(postconf -x -h mydestination)"
    if mydest_contains "$expanded_mydest" "$fqdn"; then
        echo "mydestination already includes ${fqdn}"
    else
        current_mydest="$(postconf -h mydestination)"
        current_mydest="${current_mydest#"${current_mydest%%[![:space:],]*}"}"
        current_mydest="${current_mydest%"${current_mydest##*[![:space:]]}"}"
        if [ -z "$current_mydest" ]; then
            new_mydest='$myhostname, localhost.$mydomain, localhost'
        else
            new_mydest="\$myhostname, ${current_mydest}"
        fi
        echo "updating mydestination to include \$myhostname: ${new_mydest}"
        postconf -e "mydestination = ${new_mydest}"
        mark_pending reload
    fi

    current_myorigin="$(postconf -h myorigin)"
    if [ "$current_myorigin" = "/etc/mailname" ]; then
        mailname_file=/etc/mailname
        current_mailname=""
        if [ -f "$mailname_file" ]; then
            IFS= read -r current_mailname < "$mailname_file" || true
            current_mailname="${current_mailname#"${current_mailname%%[![:space:]]*}"}"
            current_mailname="${current_mailname%"${current_mailname##*[![:space:]]}"}"
        fi
        if [ "${current_mailname,,}" != "$fqdn" ]; then
            echo "updating ${mailname_file} to ${fqdn} (was '${current_mailname}')"
            # write in place to keep ownership, permissions and SELinux context
            printf '%s\n' "$fqdn" > "$mailname_file"
            mark_pending reload
        else
            echo "${mailname_file} is already ${fqdn}"
        fi
    fi
else
    echo "WARNING: hostname '${fqdn_raw}' is not a usable FQDN; leaving myhostname and mydestination unchanged" >&2
fi

if [ "$main_cf_changed" -eq 1 ]; then
    echo "checking postfix configuration"
    postfix check
fi

# --- /etc/aliases -----------------------------------------------------------

# replace (or uncomment) the root: line, or append it when missing; the value
# is passed through the environment so that /, & and \ need no escaping
aliases=/etc/aliases
[ -e "$aliases" ] || touch "$aliases"
new_aliases="$(mktemp)"
trap 'rm -f "$new_aliases"' EXIT
NEW_ROOT="root: ${root_email}" awk '
    /^#?root:/ { if (!done) { print ENVIRON["NEW_ROOT"]; done = 1 }; next }
    { print }
    END { if (!done) print ENVIRON["NEW_ROOT"] }
' "$aliases" > "$new_aliases"

if cmp -s "$new_aliases" "$aliases"; then
    echo "${aliases} already up to date"
else
    # write in place to keep ownership, permissions and SELinux context
    cat "$new_aliases" > "$aliases"
    echo "updated ${aliases}, now it has following line:"
fi
grep '^root:' "$aliases"
echo "reloading postfix aliases database"
newaliases

# --- data and queue directories ---------------------------------------------

# The RHEL-family package lists /var/lib/postfix and /var/spool/postfix as
# %ghost, so rpm neither creates nor labels them. When they are created from
# this (unconfined) shell, e.g. by `postfix check` above, they inherit the
# parent's SELinux type (var_lib_t) and postfix/master is denied creating
# master.lock; the unit only relabels /var/spool/postfix/pid. Create them with
# the packaged ownership and mode when missing and restore their contexts.
[ -d /var/lib/postfix ] || install -d -m 0700 -o postfix -g root /var/lib/postfix
[ -d /var/spool/postfix ] || install -d -m 0755 -o root -g root /var/spool/postfix
if command -v selinuxenabled > /dev/null 2>&1 && selinuxenabled \
    && command -v restorecon > /dev/null 2>&1; then
    echo "restoring SELinux contexts of postfix directories"
    restorecon -Rv /var/lib/postfix /var/spool/postfix
fi

# --- service ----------------------------------------------------------------

systemctl enable postfix
if systemctl is-active --quiet postfix; then
    if [ "$daemon_dir_changed" -eq 1 ]; then
        echo "restarting postfix to apply daemon_directory change"
        systemctl restart postfix
    elif [ "$main_cf_changed" -eq 1 ]; then
        echo "reloading postfix to apply configuration changes"
        systemctl reload postfix
    else
        echo "postfix is already active and configuration is unchanged"
    fi
else
    systemctl start postfix
fi

rm -f "$pending_file"
