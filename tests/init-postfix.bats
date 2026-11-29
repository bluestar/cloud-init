#!/usr/bin/env bats
# Tests for modules/init-postfix.sh. postfix, systemctl, newaliases and
# `uname -n` are replaced by stubs from tests/stubs; /etc/aliases by a temp file.

# Inside the bwrap sandbox (tests/run.sh) /etc is an empty tmpfs and the real
# /etc/aliases is used. Without it, a temp file is used via ALIASES_FILE.
setup() {
    if [ -z "${SANDBOXED:-}" ] && { [ -n "${WSL_DISTRO_NAME:-}" ] || grep -qi microsoft /proc/version 2> /dev/null; }; then
        skip "the module refuses to run under WSL; use tests/run.sh (bwrap) or CI"
    fi
    REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
    MODULE="${MODULE:-$REPO/modules/init-postfix.sh}"
    export STUB_LOG="$BATS_TEST_TMPDIR/stub.log"
    if [ -n "${SANDBOXED:-}" ]; then
        ALIASES=/etc/aliases
        unset ALIASES_FILE
    else
        ALIASES="$BATS_TEST_TMPDIR/aliases"
        export ALIASES_FILE="$ALIASES"
    fi
    : > "$STUB_LOG"
    printf 'mailer-daemon: postmaster\n#root: nobody\n' > "$ALIASES"
    export PATH="$REPO/tests/stubs:$PATH"
    unset ROOT_EMAIL WSL_DISTRO_NAME
}

@test "sandbox: host configuration is not visible" {
    [ -n "${SANDBOXED:-}" ] || skip "only inside tests/run.sh"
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
    ROOT_EMAIL=ops@bluestar.test run bash "$MODULE"
    cp "$ALIASES" "$BATS_TEST_TMPDIR/before"
    ROOT_EMAIL=ops@bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    cmp "$ALIASES" "$BATS_TEST_TMPDIR/before"
    [[ "$output" == *"already up to date"* ]]
}

@test "enables postfix and rebuilds the aliases database" {
    ROOT_EMAIL=ops@bluestar.test run bash "$MODULE"
    grep -q 'systemctl enable postfix' "$STUB_LOG"
    grep -q 'systemctl start postfix' "$STUB_LOG"
    grep -q '^newaliases' "$STUB_LOG"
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
