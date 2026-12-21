#!/usr/bin/env bats
# Tests for modules/init-postfix.sh. postfix, postconf, systemctl, newaliases,
# install, selinuxenabled, restorecon and `uname -n` are replaced by stubs from
# tests/stubs.

# The tests must run inside the bwrap sandbox (tests/run.sh): the module
# writes the real /etc/aliases and /etc/mailname and creates directories in
# /var, which there are empty tmpfs mounts.
setup() {
    if [ -z "${SANDBOXED:-}" ]; then
        echo "run the tests with tests/run.sh: they must not touch the host's /etc" >&2
        return 1
    fi
    ALIASES=/etc/aliases
    MAILNAME=/etc/mailname
    PENDING=/opt/cloud-init/postfix.pending
    REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
    MODULE="${MODULE:-$REPO/modules/init-postfix.sh}"
    export STUB_LOG="$BATS_TEST_TMPDIR/stub.log"
    export PC_STATE="$BATS_TEST_TMPDIR/postconf"
    mkdir -p "$PC_STATE"
    : > "$STUB_LOG"
    printf 'mailer-daemon: postmaster\n#root: nobody\n' > "$ALIASES"
    rm -f "$MAILNAME" "$PENDING"
    rm -rf /var/lib/postfix /var/spool/postfix
    export PATH="$REPO/tests/stubs:$PATH"
    unset ROOT_EMAIL WSL_DISTRO_NAME FAKE_HOST FAKE_POSTFIX_ACTIVE FAKE_POSTFIX_CHECK_FAIL FAKE_SYSTEMCTL_FAIL FAKE_SELINUX
}

# line number of the first stub log entry matching an ERE
log_line() { grep -n -m1 -E "$1" "$STUB_LOG" | cut -d: -f1; }

@test "sandbox: host configuration is not visible" {
    [ ! -e /etc/passwd ]
    [ ! -e /etc/ssh ]
    [ ! -e /etc/postfix ]
    [ ! -e /root ]
    [ ! -e /home ]
}

@test "refuses to run under WSL" {
    WSL_DISTRO_NAME=Ubuntu run bash "$MODULE"
    [ "$status" -eq 1 ]
    [[ "$output" == *"WSL detected"* ]]
    ! grep -q systemctl "$STUB_LOG"
    ! grep -q postconf "$STUB_LOG"
}

root_line() { grep '^root:' "$ALIASES"; }

@test "derives support@<domain> from the hostname" {
    FAKE_HOST=server1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    [ "$(root_line)" = "root: support@bluestar.test" ]
    [[ "$output" == *"derived support@bluestar.test from hostname server1.bluestar.test"* ]]
}

@test "strips only the first label" {
    FAKE_HOST=server1.eu.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    [ "$(root_line)" = "root: support@eu.bluestar.test" ]
}

@test "fails without changes when the hostname has no domain" {
    for host in server1 server1.localdomain server1.localhost "server1.(none)"; do
        FAKE_HOST="$host" run bash "$MODULE"
        [ "$status" -eq 1 ]
        [[ "$output" == *ROOT_EMAIL* ]]
    done
    [ "$(cat "$ALIASES")" = "$(printf 'mailer-daemon: postmaster\n#root: nobody')" ]
    ! grep -q systemctl "$STUB_LOG"
    ! grep -q postconf "$STUB_LOG"
}

@test "ROOT_EMAIL takes precedence over the hostname" {
    ROOT_EMAIL=ops@bluestar.test FAKE_HOST=server1.other.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    [ "$(root_line)" = "root: ops@bluestar.test" ]
    [[ "$output" == *"ROOT_EMAIL=ops@bluestar.test from the environment"* ]]
}

@test "a comma-separated list is written as given" {
    ROOT_EMAIL=a@bluestar.test,b@bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    [ "$(root_line)" = "root: a@bluestar.test,b@bluestar.test" ]
}

@test "invalid values are rejected without touching the system" {
    for value in "   " "a b@bluestar.test" "a@bluestar.test," 'a\b@bluestar.test' "a&b@bluestar.test" "a/b@bluestar.test" "plain"; do
        ROOT_EMAIL="$value" FAKE_HOST=server1.bluestar.test run bash "$MODULE"
        [ "$status" -eq 1 ] || { echo "accepted: '$value'"; return 1; }
    done
    [ "$(cat "$ALIASES")" = "$(printf 'mailer-daemon: postmaster\n#root: nobody')" ]
    ! grep -q systemctl "$STUB_LOG"
    ! grep -q postconf "$STUB_LOG"
}

@test "an empty ROOT_EMAIL falls back to the hostname" {
    ROOT_EMAIL="" FAKE_HOST=server1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    [ "$(root_line)" = "root: support@bluestar.test" ]
}

@test "adds the root: line when missing" {
    printf 'mailer-daemon: postmaster' > "$ALIASES"
    ROOT_EMAIL=ops@bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    [ "$(root_line)" = "root: ops@bluestar.test" ]
    grep -q '^mailer-daemon: postmaster$' "$ALIASES"
}

@test "replaces an existing root: line" {
    printf 'root: old@bluestar.test\n' > "$ALIASES"
    ROOT_EMAIL=ops@bluestar.test run bash "$MODULE"
    [ "$(grep -c '^root:' "$ALIASES")" -eq 1 ]
    [ "$(root_line)" = "root: ops@bluestar.test" ]
}

@test "a second run with the same value changes nothing" {
    ROOT_EMAIL=ops@bluestar.test FAKE_POSTFIX_ACTIVE=1 run bash "$MODULE"
    [ "$status" -eq 0 ]
    cp "$ALIASES" "$BATS_TEST_TMPDIR/before"
    : > "$STUB_LOG"
    ROOT_EMAIL=ops@bluestar.test FAKE_POSTFIX_ACTIVE=1 run bash "$MODULE"
    [ "$status" -eq 0 ]
    cmp "$ALIASES" "$BATS_TEST_TMPDIR/before"
    [[ "$output" == *"already up to date"* ]]
    ! grep -q '^postconf -e' "$STUB_LOG"
    ! grep -q '^postfix check' "$STUB_LOG"
    ! grep -q 'systemctl reload' "$STUB_LOG"
    ! grep -q 'systemctl restart' "$STUB_LOG"
}

@test "enables postfix and rebuilds the aliases database" {
    ROOT_EMAIL=ops@bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    grep -q 'systemctl enable postfix' "$STUB_LOG"
    grep -q 'systemctl start postfix' "$STUB_LOG"
    grep -q '^newaliases' "$STUB_LOG"
}

@test "creates missing postfix directories with the packaged ownership" {
    ROOT_EMAIL=ops@bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    grep -qx 'install -d -m 0700 -o postfix -g root /var/lib/postfix' "$STUB_LOG"
    grep -qx 'install -d -m 0755 -o root -g root /var/spool/postfix' "$STUB_LOG"
    [ "$(log_line '^install ')" -lt "$(log_line '^systemctl start')" ]
}

@test "leaves existing postfix directories alone" {
    mkdir -p /var/lib/postfix /var/spool/postfix
    ROOT_EMAIL=ops@bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    ! grep -q '^install' "$STUB_LOG"
}

@test "restores SELinux contexts after postfix check and before starting" {
    FAKE_SELINUX=1 ROOT_EMAIL=ops@bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    grep -qx 'restorecon -Rv /var/lib/postfix /var/spool/postfix' "$STUB_LOG"
    # postfix check (myhostname was unset) can create the directories itself
    [ "$(log_line '^postfix check')" -lt "$(log_line '^restorecon')" ]
    [ "$(log_line '^install ')" -lt "$(log_line '^restorecon')" ]
    [ "$(log_line '^restorecon')" -lt "$(log_line '^systemctl start')" ]
}

@test "restores SELinux contexts before reloading an active postfix" {
    FAKE_SELINUX=1 FAKE_POSTFIX_ACTIVE=1 ROOT_EMAIL=ops@bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    [ "$(log_line '^restorecon')" -lt "$(log_line '^systemctl reload')" ]
}

@test "skips restorecon when SELinux is disabled" {
    ROOT_EMAIL=ops@bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    ! grep -q '^restorecon' "$STUB_LOG"
}

@test "skips restorecon when it is not installed" {
    # stubs without restorecon, plus only the basic tools
    mkdir "$BATS_TEST_TMPDIR/norestorecon"
    for c in bash grep cat mktemp awk cmp rm touch dirname mkdir; do
        ln -s "$(command -v "$c")" "$BATS_TEST_TMPDIR/norestorecon/$c"
    done
    for s in "$REPO"/tests/stubs/*; do
        [ "$(basename "$s")" = restorecon ] || ln -s "$s" "$BATS_TEST_TMPDIR/norestorecon/"
    done
    FAKE_SELINUX=1 PATH="$BATS_TEST_TMPDIR/norestorecon" ROOT_EMAIL=ops@bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    ! grep -q '^restorecon' "$STUB_LOG"
    grep -q '^systemctl start postfix$' "$STUB_LOG"
}

@test "repairs RHEL daemon_directory on Ubuntu and restarts when active" {
    echo "/usr/lib/postfix/sbin" > "$PC_STATE/default_daemon_directory"
    echo "/usr/libexec/postfix" > "$PC_STATE/daemon_directory"
    FAKE_HOST=server1.bluestar.test FAKE_POSTFIX_ACTIVE=1 run bash "$MODULE"
    [ "$status" -eq 0 ]
    grep -q '^postconf -e daemon_directory = /usr/lib/postfix/sbin$' "$STUB_LOG"
    grep -q '^postfix check$' "$STUB_LOG"
    grep -q '^systemctl restart postfix$' "$STUB_LOG"
    ! grep -q '^systemctl reload postfix$' "$STUB_LOG"
    [ "$(cat "$PC_STATE/daemon_directory")" = "/usr/lib/postfix/sbin" ]
}

@test "leaves matching RHEL daemon_directory untouched" {
    echo "/usr/libexec/postfix" > "$PC_STATE/default_daemon_directory"
    echo "/usr/libexec/postfix" > "$PC_STATE/daemon_directory"
    echo "server1.bluestar.test" > "$PC_STATE/myhostname"
    FAKE_HOST=server1.bluestar.test FAKE_POSTFIX_ACTIVE=1 run bash "$MODULE"
    [ "$status" -eq 0 ]
    ! grep -q 'daemon_directory' "$STUB_LOG"
    ! grep -q '^postfix check$' "$STUB_LOG"
    ! grep -q '^systemctl restart postfix$' "$STUB_LOG"
    ! grep -q '^systemctl reload postfix$' "$STUB_LOG"
}

@test "sets myhostname explicitly when unset and reloads when active" {
    FAKE_HOST=server1.bluestar.test FAKE_POSTFIX_ACTIVE=1 run bash "$MODULE"
    [ "$status" -eq 0 ]
    grep -q '^postconf -e myhostname = server1.bluestar.test$' "$STUB_LOG"
    grep -q '^postfix check$' "$STUB_LOG"
    grep -q '^systemctl reload postfix$' "$STUB_LOG"
    ! grep -q 'mydestination' "$STUB_LOG"
    [ "$(cat "$PC_STATE/myhostname")" = "server1.bluestar.test" ]
}

@test "replaces a short or stale myhostname with the FQDN" {
    echo "ubuntu" > "$PC_STATE/myhostname"
    FAKE_HOST=server1.bluestar.test FAKE_POSTFIX_ACTIVE=1 run bash "$MODULE"
    [ "$status" -eq 0 ]
    grep -q '^postconf -e myhostname = server1.bluestar.test$' "$STUB_LOG"
    [ "$(cat "$PC_STATE/myhostname")" = "server1.bluestar.test" ]
}

@test "prepends \$myhostname to mydestination when missing" {
    echo 'localhost.$mydomain, localhost, localhost.localdomain' > "$PC_STATE/mydestination"
    FAKE_HOST=server1.bluestar.test FAKE_POSTFIX_ACTIVE=1 run bash "$MODULE"
    [ "$status" -eq 0 ]
    grep -q '^postconf -e mydestination = \$myhostname, localhost\.\$mydomain, localhost, localhost\.localdomain$' "$STUB_LOG"
    [ "$(cat "$PC_STATE/mydestination")" = '$myhostname, localhost.$mydomain, localhost, localhost.localdomain' ]
}

@test "sets default mydestination when empty" {
    : > "$PC_STATE/mydestination"
    FAKE_HOST=server1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    [ "$(cat "$PC_STATE/mydestination")" = '$myhostname, localhost.$mydomain, localhost' ]
}

@test "updates /etc/mailname when myorigin is /etc/mailname" {
    echo "/etc/mailname" > "$PC_STATE/myorigin"
    echo "ubuntu" > "$MAILNAME"
    FAKE_HOST=server1.bluestar.test FAKE_POSTFIX_ACTIVE=1 run bash "$MODULE"
    [ "$status" -eq 0 ]
    [ "$(cat "$MAILNAME")" = "server1.bluestar.test" ]
    grep -q '^postfix check$' "$STUB_LOG"
    grep -q '^systemctl reload postfix$' "$STUB_LOG"
}

@test "does not create /etc/mailname when myorigin is not /etc/mailname" {
    FAKE_HOST=server1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    [ ! -e "$MAILNAME" ]
}

@test "warns and skips myhostname when ROOT_EMAIL is set but hostname is not an FQDN" {
    echo "oldhost" > "$PC_STATE/myhostname"
    echo "/usr/lib/postfix/sbin" > "$PC_STATE/default_daemon_directory"
    echo "/usr/libexec/postfix" > "$PC_STATE/daemon_directory"
    ROOT_EMAIL=ops@bluestar.test FAKE_HOST=shortbox run bash "$MODULE"
    [ "$status" -eq 0 ]
    [[ "$output" == *"WARNING: hostname 'shortbox' is not a usable FQDN"* ]]
    [ "$(cat "$PC_STATE/myhostname")" = "oldhost" ]
    [ "$(cat "$PC_STATE/daemon_directory")" = "/usr/lib/postfix/sbin" ]
    [ "$(root_line)" = "root: ops@bluestar.test" ]
}

@test "fails before reloading or starting when postfix check fails" {
    FAKE_HOST=server1.bluestar.test FAKE_POSTFIX_CHECK_FAIL=1 run bash "$MODULE"
    [ "$status" -eq 1 ]
    grep -q '^postfix check$' "$STUB_LOG"
    ! grep -q '^newaliases' "$STUB_LOG"
    ! grep -q '^systemctl' "$STUB_LOG"
    [ "$(cat "$PENDING")" = "reload" ]
}

@test "retries postfix check and reload after a failed postfix check" {
    FAKE_HOST=server1.bluestar.test FAKE_POSTFIX_ACTIVE=1 FAKE_POSTFIX_CHECK_FAIL=1 run bash "$MODULE"
    [ "$status" -eq 1 ]
    [ "$(cat "$PENDING")" = "reload" ]

    # a rerun while postfix check still fails must not falsely report success
    : > "$STUB_LOG"
    FAKE_HOST=server1.bluestar.test FAKE_POSTFIX_ACTIVE=1 FAKE_POSTFIX_CHECK_FAIL=1 run bash "$MODULE"
    [ "$status" -eq 1 ]
    grep -q '^postfix check$' "$STUB_LOG"
    ! grep -q '^systemctl' "$STUB_LOG"

    # once validation passes, the retry applies the pending reload and clears the marker
    : > "$STUB_LOG"
    FAKE_HOST=server1.bluestar.test FAKE_POSTFIX_ACTIVE=1 run bash "$MODULE"
    [ "$status" -eq 0 ]
    grep -q '^postfix check$' "$STUB_LOG"
    grep -q '^systemctl reload postfix$' "$STUB_LOG"
    [ ! -e "$PENDING" ]

    # subsequent run is a clean no-op
    : > "$STUB_LOG"
    FAKE_HOST=server1.bluestar.test FAKE_POSTFIX_ACTIVE=1 run bash "$MODULE"
    [ "$status" -eq 0 ]
    ! grep -q '^postfix check$' "$STUB_LOG"
    ! grep -q 'systemctl reload' "$STUB_LOG"
}

@test "retries reload after a failed systemctl reload" {
    FAKE_HOST=server1.bluestar.test FAKE_POSTFIX_ACTIVE=1 FAKE_SYSTEMCTL_FAIL=reload run bash "$MODULE"
    [ "$status" -eq 1 ]
    [ "$(cat "$PENDING")" = "reload" ]

    : > "$STUB_LOG"
    FAKE_HOST=server1.bluestar.test FAKE_POSTFIX_ACTIVE=1 run bash "$MODULE"
    [ "$status" -eq 0 ]
    grep -q '^postfix check$' "$STUB_LOG"
    grep -q '^systemctl reload postfix$' "$STUB_LOG"
    [ ! -e "$PENDING" ]
}

@test "preserves pending restart after a failed systemctl restart" {
    echo "/usr/lib/postfix/sbin" > "$PC_STATE/default_daemon_directory"
    echo "/usr/libexec/postfix" > "$PC_STATE/daemon_directory"
    FAKE_HOST=server1.bluestar.test FAKE_POSTFIX_ACTIVE=1 FAKE_SYSTEMCTL_FAIL=restart run bash "$MODULE"
    [ "$status" -eq 1 ]
    [ "$(cat "$PENDING")" = "restart" ]

    : > "$STUB_LOG"
    FAKE_HOST=server1.bluestar.test FAKE_POSTFIX_ACTIVE=1 run bash "$MODULE"
    [ "$status" -eq 0 ]
    grep -q '^postfix check$' "$STUB_LOG"
    grep -q '^systemctl restart postfix$' "$STUB_LOG"
    ! grep -q '^systemctl reload postfix$' "$STUB_LOG"
    [ ! -e "$PENDING" ]
}

@test "exits 1 when postconf is missing" {
    mkdir "$BATS_TEST_TMPDIR/nopostconf"
    for c in bash grep cat mktemp awk cmp rm touch; do
        ln -s "$(command -v "$c")" "$BATS_TEST_TMPDIR/nopostconf/$c"
    done
    ln -s "$REPO/tests/stubs/postfix" "$BATS_TEST_TMPDIR/nopostconf/postfix"
    PATH="$BATS_TEST_TMPDIR/nopostconf" ROOT_EMAIL=ops@bluestar.test run bash "$MODULE"
    [ "$status" -eq 1 ]
    [[ "$output" == *"postconf not found"* ]]
}

@test "exits 254 when postfix is not installed" {
    # a PATH without the postfix stub, keeping only the basic tools
    mkdir "$BATS_TEST_TMPDIR/nopostfix"
    for c in bash grep cat mktemp awk cmp rm touch; do
        ln -s "$(command -v $c)" "$BATS_TEST_TMPDIR/nopostfix/$c"
    done
    PATH="$BATS_TEST_TMPDIR/nopostfix" ROOT_EMAIL=ops@bluestar.test run bash "$MODULE"
    [ "$status" -eq 254 ]
}
