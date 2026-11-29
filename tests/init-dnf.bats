#!/usr/bin/env bats
# Tests for the jq version message of modules/init-dnf.sh. dnf, jq and rpm are
# replaced by stubs that live in a per-test directory, so that the real jq
# used by the other tests stays visible to them.

setup() {
    if [ -z "${SANDBOXED:-}" ]; then
        echo "run the tests with tests/run.sh: they must not touch the host" >&2
        return 1
    fi
    REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
    MODULE="$REPO/modules/init-dnf.sh"
    unset WSL_DISTRO_NAME
    printf 'NAME="AlmaLinux"\nVERSION_ID="10.3"\n' > /etc/os-release
    STUBS="$BATS_TEST_TMPDIR/bin"
    mkdir "$STUBS"
    printf '#!/bin/bash\nexit 0\n' > "$STUBS/dnf"
    printf '#!/bin/bash\necho "${FAKE_JQ_VERSION-}"\n' > "$STUBS/jq"
    # rpm -q --qf '%{VERSION}' jq prints the version without a newline
    printf '#!/bin/bash\n[ -n "${FAKE_RPM_VERSION-}" ] || exit 1\nprintf "%%s" "$FAKE_RPM_VERSION"\n' > "$STUBS/rpm"
    chmod +x "$STUBS"/*
    export PATH="$STUBS:$PATH"
    export FAKE_RPM_VERSION=1.7.1
}

@test "jq --version without a number falls back to the package version" {
    FAKE_JQ_VERSION="jq-" run bash "$MODULE"
    [ "$status" -eq 0 ]
    [[ "$output" == *"jq version 1.7.1 is installed"* ]]
}

@test "an empty jq --version falls back to the package version" {
    FAKE_JQ_VERSION="" run bash "$MODULE"
    [[ "$output" == *"jq version 1.7.1 is installed"* ]]
}

@test "a normal jq --version loses its jq- prefix" {
    FAKE_JQ_VERSION="jq-1.7.1" run bash "$MODULE"
    [ "$status" -eq 0 ]
    [[ "$output" == *"jq version 1.7.1 is installed"* ]]
}

@test "unknown is printed when neither jq nor rpm know the version" {
    FAKE_JQ_VERSION="jq-" FAKE_RPM_VERSION="" run bash "$MODULE"
    [ "$status" -eq 0 ]
    [[ "$output" == *"jq version unknown is installed"* ]]
}
