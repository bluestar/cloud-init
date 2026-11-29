#!/usr/bin/env bats
# Tests for modules/init-hardware.sh. smartctl, systemd-detect-virt, dmesg and
# systemctl are replaced by stubs from tests/stubs; smartctl answers with the
# JSON files in tests/fixtures.

# The tests must run inside the bwrap sandbox (tests/run.sh): the module
# writes /opt/cloud-init/hardware.json, which there is a throwaway tmpfs.
setup() {
    if [ -z "${SANDBOXED:-}" ]; then
        echo "run the tests with tests/run.sh: they must not touch the host" >&2
        return 1
    fi
    REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
    MODULE="$REPO/modules/init-hardware.sh"
    REPORT=/opt/cloud-init/hardware.json
    export STUB_LOG="$BATS_TEST_TMPDIR/stub.log"
    : > "$STUB_LOG"
    rm -f "$REPORT"
    export PATH="$REPO/tests/stubs:$PATH"
    unset WSL_DISTRO_NAME FAKE_VIRT FAKE_DMESG
    export FAKE_DISKS="/dev/sda:sat:sda /dev/nvme0:nvme:nvme0"
}

@test "refuses to run under WSL" {
    WSL_DISTRO_NAME=Ubuntu run bash "$MODULE"
    [ "$status" -eq 1 ]
    [[ "$output" == *"WSL detected"* ]]
}

@test "skips virtual machines and containers without touching anything" {
    for virt in kvm lxc docker; do
        FAKE_VIRT=$virt run bash "$MODULE"
        [ "$status" -eq 254 ]
        [[ "$output" == *"$virt"* ]]
    done
    [ ! -e "$REPORT" ]
    [ ! -s "$STUB_LOG" ]
}

@test "skips when systemd-detect-virt is not available" {
    # a PATH with the stubs but without a real systemd-detect-virt
    mkdir "$BATS_TEST_TMPDIR/bin"
    for t in bash grep jq cat dirname readlink; do ln -s "$(command -v "$t")" "$BATS_TEST_TMPDIR/bin/$t"; done
    PATH="$BATS_TEST_TMPDIR/bin" run /usr/bin/env bash "$MODULE"
    [ "$status" -eq 254 ]
    [[ "$output" == *"systemd-detect-virt not found"* ]]
    [ ! -e "$REPORT" ]
}

@test "healthy SATA and NVMe disks: table, report, smartd enabled, exit 0" {
    run bash "$MODULE"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Samsung SSD 870"* ]]
    [[ "$output" == *"WD Black SN850"* ]]
    [[ "$output" == *"no warnings"* ]]
    grep -q "systemctl enable --now smartd" "$STUB_LOG"
    [ "$(stat -c %a "$REPORT")" = 644 ]
    jq -e '(.disks | length) == 2
        and .disks[0].serial == "S1ABC"
        and .disks[0].power_on_hours == 1234
        and .disks[0].power_cycles == 56
        and .disks[0].reallocated_sectors == 0
        and .disks[1].nvme_percentage_used == 3
        and (.warnings | length) == 0
        and (.failures | length) == 0' "$REPORT"
}

@test "a second run gives the same report" {
    run bash "$MODULE"
    [ "$status" -eq 0 ]
    first="$(cat "$REPORT")"
    run bash "$MODULE"
    [ "$status" -eq 0 ]
    [ "$(cat "$REPORT")" = "$first" ]
}

@test "a failing disk makes the module exit 1" {
    FAKE_DISKS="/dev/sda:sat:sda-failing" run bash "$MODULE"
    [ "$status" -eq 1 ]
    [[ "$output" == *"overall SMART health check failed"* ]]
    jq -e '.failures | length == 1' "$REPORT"
}

@test "sector counts and old disks are warnings, not failures" {
    FAKE_DISKS="/dev/sda:sat:sda-failing" run bash "$MODULE"
    jq -e '.disks[0] | .reallocated_sectors == 8 and .pending_sectors == 2 and .uncorrectable_sectors == 1' "$REPORT"
    jq -e '.warnings | map(select(test("reallocated|pending|uncorrectable|power-on"))) | length == 4' "$REPORT"
}

@test "worn NVMe warns and a non-zero critical_warning fails" {
    FAKE_DISKS="/dev/nvme0:nvme:nvme0-worn" run bash "$MODULE"
    [ "$status" -eq 1 ]
    jq -e '(.warnings | any(test("85% used"))) and (.failures | any(test("critical_warning is 4")))' "$REPORT"
}

@test "SATA links below 6.0 Gbps are warnings" {
    FAKE_DMESG=$'ata1: SATA link up 6.0 Gbps (SStatus 133 SControl 300)\nata2: SATA link up 3.0 Gbps (SStatus 123 SControl 300)\nata3: SATA link down (SStatus 0 SControl 300)\n'
    export FAKE_DMESG
    run bash "$MODULE"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "SATA link ata2: 3"(\.0)?" Gbps" ]]
    jq -e '(.sata_links | length) == 2 and (.warnings | length) == 1 and (.warnings[0] | test("ata2"))' "$REPORT"
}

@test "no disks: empty report, exit 0" {
    FAKE_DISKS="" run bash "$MODULE"
    [ "$status" -eq 0 ]
    [[ "$output" == *"no disks found"* ]]
    jq -e '.disks == []' "$REPORT"
}

@test "an unreadable disk is a warning" {
    FAKE_DISKS="/dev/sdb:sat:missing" run bash "$MODULE"
    [ "$status" -eq 0 ]
    jq -e '.warnings | any(test("could not read SMART data"))' "$REPORT"
}
