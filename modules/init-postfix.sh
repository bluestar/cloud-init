#!/bin/bash

# Forwards root's mail to ROOT_EMAIL (a single address or a comma-separated
# list). When ROOT_EMAIL is not set, support@<domain> is derived from the
# kernel hostname (uname -n), which must be set to the FQDN:
# serverX.domain.tld -> support@domain.tld. When the hostname has no usable
# domain part the module fails without changing anything.

set -euo pipefail

if [ -n "${WSL_DISTRO_NAME:-}" ] || grep -qi microsoft /proc/version 2> /dev/null; then
    echo "WSL detected, refusing to run"
    exit 1
fi

if [ ! -x "$(command -v postfix)" ]; then
    echo "postfix not found, postfix configuration steps skipped"
    exit 254
fi

# resolve and validate the destination before touching the system, so that a
# failed run changes nothing
if [ -z "${ROOT_EMAIL:-}" ]; then
    # the kernel hostname (uname is always present, unlike the hostname command)
    fqdn="$(uname -n)"
    case "$fqdn" in
        *.*) domain="${fqdn#*.}" ;; # serverX.domain.tld -> domain.tld
        *) domain="" ;;             # "somethingX": no domain part
    esac
    case "${domain,,}" in
        "" | localdomain | localhost | "(none)")
            echo "ERROR: ROOT_EMAIL is not set and hostname '${fqdn}' has no domain; set ROOT_EMAIL or configure an FQDN" >&2
            exit 1
            ;;
    esac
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

systemctl enable postfix
systemctl start postfix

# replace (or uncomment) the root: line, or append it when missing; the value
# is passed through the environment so that /, & and \ need no escaping
aliases="${ALIASES_FILE:-/etc/aliases}"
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
