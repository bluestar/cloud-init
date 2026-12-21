#!/usr/bin/env bats
# Tests for modules/init-hostname.sh. hostnamectl (stateful), ip,
# systemd-detect-virt and `uname` are replaced by stubs from tests/stubs.

# The tests must run inside the bwrap sandbox (tests/run.sh): the module
# writes /etc/hosts and /etc/cloud, which there are throwaway tmpfs mounts.
setup() {
    if [ -z "${SANDBOXED:-}" ]; then
        echo "run the tests with tests/run.sh: they must not touch the host" >&2
        return 1
    fi
    REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
    MODULE="$REPO/modules/init-hostname.sh"
    CFG=/etc/cloud/cloud.cfg.d/99-bluestar-hostname.cfg
    export STUB_LOG="$BATS_TEST_TMPDIR/stub.log"
    : > "$STUB_LOG"
    export HC_STATE="$BATS_TEST_TMPDIR/hc"
    mkdir -p "$HC_STATE"
    echo localhost > "$HC_STATE/hostname"
    rm -rf /etc/cloud /etc/hosts /etc/hosts.bak
    printf '127.0.0.1 localhost\n::1 localhost ip6-localhost\n' > /etc/hosts
    export PATH="$REPO/tests/stubs:$PATH"
    unset WSL_DISTRO_NAME FQDN FAKE_VIRT FAKE_IP6 FAKE_ADDRS6 FAKE_AAAA FAKE_DEV6 HOST_IPV6
    export FAKE_IP4=10.0.0.5
    export FAKE_VIRT=kvm
}

hostname_now() { cat "$HC_STATE/hostname"; }

@test "refuses to run under WSL" {
    WSL_DISTRO_NAME=Ubuntu run bash "$MODULE"
    [ "$status" -eq 1 ]
    [[ "$output" == *"WSL detected"* ]]
}

@test "FQDN sets hostname, chassis vm and the hosts line" {
    FQDN=newhost1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    [ "$(hostname_now)" = newhost1.bluestar.test ]
    [ "$(cat "$HC_STATE/chassis")" = vm ]
    grep -qx '10.0.0.5 newhost1.bluestar.test newhost1' /etc/hosts
    grep -qx '127.0.0.1 localhost' /etc/hosts
    [[ "$output" == *"10.0.0.5 newhost1.bluestar.test newhost1"* ]]
}

@test "bare metal gets chassis server" {
    FAKE_VIRT=none FQDN=h1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    [ "$(cat "$HC_STATE/chassis")" = server ]
}

@test "container: chassis is left unchanged" {
    FAKE_VIRT=docker FQDN=h1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    [ ! -s "$HC_STATE/chassis" ]
    ! grep -q set-chassis "$STUB_LOG"
}

@test "a fully qualified static hostname is used without FQDN" {
    echo existing1.bluestar.test > "$HC_STATE/hostname"
    run bash "$MODULE"
    [ "$status" -eq 0 ]
    ! grep -q set-hostname "$STUB_LOG"
    grep -qx '10.0.0.5 existing1.bluestar.test existing1' /etc/hosts
}

@test "without FQDN and a short hostname the module is skipped" {
    echo plainhost > "$HC_STATE/hostname"
    run bash "$MODULE"
    [ "$status" -eq 254 ]
    [ "$(hostname_now)" = plainhost ]
    [ ! -s "$STUB_LOG" ]
    diff /etc/hosts <(printf '127.0.0.1 localhost\n::1 localhost ip6-localhost\n')
}

@test "invalid FQDN values exit 1 without changes" {
    for bad in Host.Bluestar.Test nodot bad_label.bluestar.test -a.bluestar.test a-.bluestar.test a..bluestar.test host.bluestar.test. "a b.bluestar.test" \
        "$(printf 'a%.0s' {1..64}).bluestar.test" "$(printf 'a%.0s' {1..62}).$(printf 'b%.0s' {1..62}).$(printf 'c%.0s' {1..62}).$(printf 'd%.0s' {1..62}).test"; do
        FQDN="$bad" run bash "$MODULE"
        [ "$status" -eq 1 ]
    done
    [ "$(hostname_now)" = localhost ]
    [ ! -s "$STUB_LOG" ]
}

@test "a second run changes nothing" {
    FQDN=newhost1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    hosts_first="$(cat /etc/hosts)"
    : > "$STUB_LOG"
    FQDN=newhost1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    [ ! -s "$STUB_LOG" ]
    [ "$(cat /etc/hosts)" = "$hosts_first" ]
    [[ "$output" == *"already up to date"* ]]
}

@test "other lines naming the host are cleaned up, localhost and others kept" {
    cat > /etc/hosts <<'HOSTS'
127.0.0.1 localhost
127.0.1.1 oldname.bluestar.test oldname
127.0.1.1 newhost1
::1 localhost ip6-localhost
10.9.9.9 newhost1.bluestar.test newhost1
10.9.9.8 newhost1 db.bluestar.test
10.1.1.1 other.bluestar.test
# comment newhost1
HOSTS
    echo oldname.bluestar.test > "$HC_STATE/hostname"
    FQDN=newhost1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    diff /etc/hosts - <<'HOSTS'
127.0.0.1 localhost
::1 localhost ip6-localhost
10.9.9.8 db.bluestar.test
10.1.1.1 other.bluestar.test
# comment newhost1
10.0.0.5 newhost1.bluestar.test newhost1
HOSTS
}

@test "loopback lines keep their address and other aliases but lose the host names" {
    cat > /etc/hosts <<'HOSTS'
127.0.0.1 localhost oldhost oldhost.bluestar.test myalias
127.0.0.1 newhost1 newhost1.bluestar.test
::1 localhost ip6-localhost oldhost # comment
HOSTS
    echo oldhost.bluestar.test > "$HC_STATE/hostname"
    FQDN=newhost1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    diff /etc/hosts - <<'HOSTS'
127.0.0.1 localhost myalias
::1 localhost ip6-localhost # comment
10.0.0.5 newhost1.bluestar.test newhost1
HOSTS
}

@test "an old hostname of localhost never strips the localhost aliases" {
    # setup leaves the static hostname at "localhost"
    FQDN=newhost1.bluestar.test run bash "$MODULE"
    grep -qx '127.0.0.1 localhost' /etc/hosts
    grep -qx '::1 localhost ip6-localhost' /etc/hosts
}

@test "hostnames that merely start like loopback aliases are removed from loopback lines" {
    printf '127.0.0.1 localhost ip6-gateway localhost-db\n::1 localhost ip6-localhost ip6-gateway.bluestar.test\n' > /etc/hosts
    FQDN=ip6-gateway.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    diff /etc/hosts - <<'HOSTS'
127.0.0.1 localhost localhost-db
::1 localhost ip6-localhost
10.0.0.5 ip6-gateway.bluestar.test ip6-gateway
HOSTS
    echo localhost-db.bluestar.test > "$HC_STATE/hostname"
    FQDN=other1.bluestar.test run bash "$MODULE"
    ! grep -q 'localhost-db' /etc/hosts
}

@test "a reserved loopback alias is not accepted as a host name" {
    for bad in localhost.bluestar.test ip6-loopback.bluestar.test; do
        FQDN="$bad" run bash "$MODULE"
        [ "$status" -eq 1 ]
        [[ "$output" == *"reserved loopback alias"* ]]
    done
}

@test "IPv6 gets its own line, link-local is ignored" {
    FAKE_IP6=2001:db8::5 FQDN=h1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    grep -qx '10.0.0.5 h1.bluestar.test h1' /etc/hosts
    grep -qx '2001:db8::5 h1.bluestar.test h1' /etc/hosts
    rm /etc/hosts.bak
    printf '127.0.0.1 localhost\n' > /etc/hosts
    FAKE_IP6=fe80::1 FQDN=h1.bluestar.test run bash "$MODULE"
    ! grep -q fe80 /etc/hosts
}

# --- inbound IPv6 selection (issue #25) --------------------------------------
# provider layout: outbound /126 transit link plus a routed /48 for inbound
LINK=2001:db8:0:306::2
ROUTED=2001:db8:307::a

ip6_line() { grep -x "$1 h1.bluestar.test h1" /etc/hosts; }
ip6_count() { grep -c -E '^[0-9a-f]*:[0-9a-f:]* h1\.' /etc/hosts || true; }

@test "single global IPv6 is used as before" {
    FAKE_IP6=2001:db8::5 FAKE_ADDRS6=2001:db8::5/64 FQDN=h1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    ip6_line 2001:db8::5
    [ "$(ip6_count)" -eq 1 ]
}

@test "link /126 plus routed /48: the routed address is chosen without DNS" {
    FAKE_IP6=$LINK FAKE_ADDRS6=$(printf '%s\n' "$LINK/126" "$ROUTED/48") FQDN=h1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    ip6_line $ROUTED
    ! grep -q "$LINK" /etc/hosts
    [[ "$output" == *"ignoring link-network"* ]]
}

@test "link /126 plus routed /48: an AAAA record that matches wins" {
    FAKE_IP6=$LINK FAKE_ADDRS6=$(printf '%s\n' "$LINK/126" "$ROUTED/48") FAKE_AAAA=$ROUTED FQDN=h1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    ip6_line $ROUTED
    [[ "$output" == *"AAAA record of h1.bluestar.test matches"* ]]
}

@test "an AAAA record that matches a /126 wins over a routed address" {
    FAKE_IP6=$ROUTED FAKE_ADDRS6=$(printf '%s\n' "$LINK/126" "$ROUTED/48") FAKE_AAAA=$LINK FQDN=h1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    ip6_line $LINK
    ! grep -q "$ROUTED" /etc/hosts
}

@test "an AAAA record that is not local is ignored" {
    FAKE_IP6=$LINK FAKE_ADDRS6=$(printf '%s\n' "$LINK/126" "$ROUTED/48") FAKE_AAAA=2001:db8:ffff::1 FQDN=h1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    ip6_line $ROUTED
}

@test "a /128 host address is not discounted: it beats the outbound /126" {
    FAKE_IP6=$LINK FAKE_ADDRS6=$(printf '%s\n' "$LINK/126" "$ROUTED/128") FQDN=h1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    ip6_line $ROUTED
    ! grep -q "$LINK" /etc/hosts
}

@test "an only /126 address is discounted but still used" {
    FAKE_IP6=$LINK FAKE_ADDRS6=$LINK/126 FQDN=h1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    ip6_line $LINK
    [[ "$output" == *"no routed address found on eth0"* ]]
}

@test "an only /127 address is discounted but still used" {
    FAKE_IP6=$LINK FAKE_ADDRS6=$LINK/127 FQDN=h1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    ip6_line $LINK
}

@test "two /126 addresses: the outbound source address wins, with a warning" {
    FAKE_IP6=2001:db8:0:307::2 FAKE_ADDRS6=$(printf '%s\n' "$LINK/126" "2001:db8:0:307::2/126") FQDN=h1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    ip6_line 2001:db8:0:307::2
    [ "$(ip6_count)" -eq 1 ]
    [[ "$output" == *"WARNING: 2 link"* ]]
}

@test "tentative, deprecated and temporary addresses are not candidates" {
    FAKE_IP6=$LINK FAKE_ADDRS6=$(printf '%s\n' "$LINK/126" "$ROUTED/48 tentative" "2001:db8:308::a/48 deprecated" "2001:db8:309::a/64 temporary") FQDN=h1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    ip6_line $LINK
}

@test "only link-local and loopback addresses: no IPv6 line" {
    FAKE_IP6=fe80::1 FAKE_ADDRS6=$(printf '%s\n' "fe80::1/64" "::1/128") FQDN=h1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    [ "$(ip6_count)" -eq 0 ]
    ! grep -q fe80 /etc/hosts
}

@test "HOST_IPV6 overrides everything, including a matching AAAA record" {
    FAKE_IP6=$LINK FAKE_ADDRS6=$(printf '%s\n' "$LINK/126" "$ROUTED/48" "2001:db8:308::a/48") FAKE_AAAA=$ROUTED \
        HOST_IPV6=2001:db8:308::a FQDN=h1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    ip6_line 2001:db8:308::a
    [ "$(ip6_count)" -eq 1 ]
}

@test "HOST_IPV6 that is invalid or not local exits 1 before any change" {
    for bad in fe80::1 ::1 :: ff02::1 ::ffff:10.0.0.1 not-an-ip 2001:db8::99 "2001:db8::5 x"; do
        FAKE_IP6=$LINK FAKE_ADDRS6=$LINK/126 HOST_IPV6="$bad" FQDN=h1.bluestar.test run bash "$MODULE"
        [ "$status" -eq 1 ]
        [[ "$output" == *"HOST_IPV6"* ]]
        [ "$(hostname_now)" = localhost ]
        [ ! -e /etc/hosts.bak ]
    done
}

@test "/etc/hosts is backed up once, before the first change" {
    FQDN=h1.bluestar.test run bash "$MODULE"
    diff /etc/hosts.bak <(printf '127.0.0.1 localhost\n::1 localhost ip6-localhost\n')
    FQDN=h2.bluestar.test run bash "$MODULE"
    ! grep -q h1 /etc/hosts.bak
}

@test "no route: hosts untouched, module still succeeds" {
    FAKE_IP4="" FQDN=h1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    [ "$(hostname_now)" = h1.bluestar.test ]
    [ ! -e /etc/hosts.bak ]
    [[ "$output" == *"no primary address"* ]]
}

@test "/etc/hosts as a symlink to a regular file is written through" {
    mv /etc/hosts /etc/hosts.real
    ln -s hosts.real /etc/hosts
    FQDN=h1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    [[ "$output" == *"is a symlink to /etc/hosts.real"* ]]
    [ -L /etc/hosts ]
    grep -qx '10.0.0.5 h1.bluestar.test h1' /etc/hosts.real
}

@test "/etc/hosts as a symlink into /run is left unchanged" {
    mkdir -p /run
    printf '127.0.0.1 localhost\n' > /run/hosts
    rm /etc/hosts
    ln -s /run/hosts /etc/hosts
    FQDN=h1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    [[ "$output" == *"non-persistent"* ]]
    [ "$(hostname_now)" = h1.bluestar.test ]
    diff /run/hosts <(printf '127.0.0.1 localhost\n')
    [ ! -e /etc/hosts.bak ]
}

@test "a dangling /etc/hosts symlink is left alone" {
    rm /etc/hosts
    ln -s /etc/nowhere /etc/hosts
    FQDN=h1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    [ ! -e /etc/nowhere ]
    [[ "$output" == *"left unchanged"* ]]
}

@test "/etc/cloud exists: preserve_hostname is written" {
    mkdir -p /etc/cloud/cloud.cfg.d
    FQDN=h1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    grep -qx 'preserve_hostname: true' "$CFG"
    ! grep -q manage_etc_hosts "$CFG"
}

@test "no /etc/cloud: nothing is created there" {
    FQDN=h1.bluestar.test run bash "$MODULE"
    [ ! -e /etc/cloud ]
}

@test "manage_etc_hosts: true is detected and switched off" {
    mkdir -p /etc/cloud/cloud.cfg.d
    echo 'manage_etc_hosts: true' > /etc/cloud/cloud.cfg
    FQDN=h1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    [[ "$output" == *"manage_etc_hosts"* ]]
    grep -qx 'manage_etc_hosts: false' "$CFG"
    # the second run still sees the original setting (not its own file)
    run bash "$MODULE"
    grep -qx 'manage_etc_hosts: false' "$CFG"
}

@test "exits 254 without hostnamectl" {
    mkdir "$BATS_TEST_TMPDIR/bin"
    for t in bash grep; do ln -s "$(command -v "$t")" "$BATS_TEST_TMPDIR/bin/$t"; done
    FQDN=h1.bluestar.test PATH="$BATS_TEST_TMPDIR/bin" run /usr/bin/env bash "$MODULE"
    [ "$status" -eq 254 ]
}

# --- SELinux contexts (issue #30) -------------------------------------------
# selinuxenabled/restorecon are absent by default; per-test stubs simulate an
# SELinux-enabled host and a host with the tools but SELinux disabled.

@test "SELinux enabled: restores contexts of the written files" {
    mkdir -p "$BATS_TEST_TMPDIR/sebin"
    printf '#!/bin/bash\nexit 0\n' > "$BATS_TEST_TMPDIR/sebin/selinuxenabled"
    printf '#!/bin/bash\necho "restorecon $*" >> "${STUB_LOG:?}"\n' > "$BATS_TEST_TMPDIR/sebin/restorecon"
    chmod +x "$BATS_TEST_TMPDIR/sebin"/*
    mkdir -p /etc/cloud/cloud.cfg.d
    PATH="$BATS_TEST_TMPDIR/sebin:$PATH" FQDN=h1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    [ -f "$CFG" ]
    [ -f /etc/hosts.bak ]
    grep -q "restorecon $CFG" "$STUB_LOG"
    grep -q "restorecon /etc/hosts.bak" "$STUB_LOG"
}

@test "SELinux disabled: restorecon is not called" {
    mkdir -p "$BATS_TEST_TMPDIR/sebin"
    printf '#!/bin/bash\nexit 1\n' > "$BATS_TEST_TMPDIR/sebin/selinuxenabled"
    printf '#!/bin/bash\necho "restorecon $*" >> "${STUB_LOG:?}"\n' > "$BATS_TEST_TMPDIR/sebin/restorecon"
    chmod +x "$BATS_TEST_TMPDIR/sebin"/*
    mkdir -p /etc/cloud/cloud.cfg.d
    PATH="$BATS_TEST_TMPDIR/sebin:$PATH" FQDN=h1.bluestar.test run bash "$MODULE"
    [ "$status" -eq 0 ]
    [ -f "$CFG" ]
    [ -f /etc/hosts.bak ]
    ! grep -q restorecon "$STUB_LOG"
}
