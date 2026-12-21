#!/usr/bin/env bats
# Tests for issue #28: minimal images can ship without sudo, which breaks
# modules/init-access.sh (sudo, /etc/sudoers.d). The package modules must
# therefore install sudo before init-access runs. Package managers are
# replaced by logging stubs; no real packages are installed.

setup() {
    if [ -z "${SANDBOXED:-}" ]; then
        echo "run the tests with tests/run.sh: they must not touch the host" >&2
        return 1
    fi
    REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
    unset WSL_DISTRO_NAME
    printf 'NAME="AlmaLinux"\nVERSION_ID="10.3"\n' > /etc/os-release
    STUBS="$BATS_TEST_TMPDIR/bin"
    mkdir -p "$STUBS"
    export STUB_LOG="$BATS_TEST_TMPDIR/stub.log"
    : > "$STUB_LOG"
    export PATH="$STUBS:$PATH"
}

# logging stub: records "<name> <args>" and succeeds
log_stub() {
    printf '#!/bin/bash\necho "%s $*" >> "${STUB_LOG:?}"\n' "$1" > "$STUBS/$1"
    chmod +x "$STUBS/$1"
}

assert_sudo_installed() {
    grep -Eq '(^|[[:space:]])install([[:space:]].*)?[[:space:]]sudo([[:space:]]|$)' "$STUB_LOG"
}

@test "init-dnf.sh installs sudo" {
    log_stub dnf
    printf '#!/bin/bash\necho "jq-1.7.1"\n' > "$STUBS/jq"
    printf '#!/bin/bash\nexit 0\n' > "$STUBS/rpm"
    chmod +x "$STUBS"/jq "$STUBS"/rpm
    run bash "$REPO/modules/init-dnf.sh"
    [ "$status" -eq 0 ]
    assert_sudo_installed
}

@test "init-apt.sh installs sudo" {
    log_stub apt-get
    printf '#!/bin/bash\ncat > /dev/null\necho "debconf-set-selections $*" >> "${STUB_LOG:?}"\n' > "$STUBS/debconf-set-selections"
    chmod +x "$STUBS/debconf-set-selections"
    run bash "$REPO/modules/init-apt.sh"
    [ "$status" -eq 0 ]
    assert_sudo_installed
}

@test "init-yum.sh installs sudo" {
    log_stub yum
    # the yum module defers to dnf when it is available, so hide every real
    # package manager: run with a minimal PATH holding only what the module
    # needs plus the yum stub
    mkdir -p "$BATS_TEST_TMPDIR/minbin"
    for t in bash grep; do ln -s "$(command -v "$t")" "$BATS_TEST_TMPDIR/minbin/$t"; done
    ln -s "$STUBS/yum" "$BATS_TEST_TMPDIR/minbin/yum"
    PATH="$BATS_TEST_TMPDIR/minbin" run /usr/bin/env bash "$REPO/modules/init-yum.sh"
    [ "$status" -eq 0 ]
    assert_sudo_installed
}

@test "init-zypper.sh installs sudo" {
    log_stub zypper
    run bash "$REPO/modules/init-zypper.sh"
    [ "$status" -eq 0 ]
    assert_sudo_installed
}
