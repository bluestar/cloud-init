#!/usr/bin/env bats
# Tests for the trusted SSH keys written by modules/init-access.sh.
# The module itself needs root and mutates users, sudoers and SSH state, so
# these tests only inspect the repository-defined key lines.

setup() {
    if [ -z "${SANDBOXED:-}" ]; then
        echo "run the tests with tests/run.sh: they must not touch the host" >&2
        return 1
    fi
    REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
    MODULE="$REPO/modules/init-access.sh"
    unset WSL_DISTRO_NAME
}

@test "refuses to run under WSL" {
    WSL_DISTRO_NAME=Ubuntu run bash "$MODULE"
    [ "$status" -eq 1 ]
    [[ "$output" == *"WSL detected"* ]]
}

@test "keeps the existing trusted keys" {
    grep -F 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIC0ndI9pVcdVnIVX1BGNoO6BUlzOPp4AkXGQ7jEwCAVt mikhail@oclondon5' "$MODULE"
    grep -F 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFumEmrzsQFyoadi9YyoCFMvNg+fGfqTaAS/ZneyBj/4 mikhail@Carminestar-M2' "$MODULE"
    grep -F 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIN276PzeQ0Vop7ieSfM+MktazQfrSBmxlrnfDkxUzsqb mikhail@Mikhail-PC' "$MODULE"
    grep -F 'ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAACAQCm97xp2GLDKMvBr6ohmgWchObBa3mnv9B+E8Vtt5DIzMM7PgPjgCGy6pCaPJ6A7l9k3ACV3lV6fKcJ84sE6GqCY5+tNF+VuzsivE16/cfAiU99ITL+7ljLGi3KnECwLWwR17M5Sig3BqQu1BG6171JDh+LFlD4O4budERA+idfNb/seZpGVH1lpYuAZyf2qbsMvCRcH7enyuclN2vMBlAVM5mkO/dz1himCuVmB2K6pic1K5x8P8pi+rmwAxzdS7uTKkx7ti+jJK//QWEUjjSNN7RW2L0zlTQyXCnYO4IevGCoTuXjzwqfpmSAsOJJ+DzEYuEw9F0aEtm6bacOP7h/uifyY99xbOBaPnnnbeoEBOM6FOzuH+YL+9Rwn92T9LQ5YdxZKHqIfhKqVgMnTKwgdQbq0X0GXHlqsg68rz/Q0T1vHmq+KOtT7+GkFrPJYMcgAEGMWdNSj9ZDS/CBYi5jX2Sr84PDfvvv7oKq26F8fA/lH3f8Z8ISD2p3mDNpoHwKXbQYEU6IARWr58aBJ0MQqxpQkgdngW5/oPE+Zt5jaghLQN/l3TlLR4ya5ysSjNQWLXlcgGSDSL+rlH+0ViTkmK9ypemSHp7KyIM4oL8lt8CtuoblJvkonFvGlFUnxTkx7rY4lk4gJAGjja7dTA8su/UTG01e5JXzNyXxMyThLw== mikhail@Mik-Snapdragon1' "$MODULE"
}

@test "trusts the Mik-Snapdragon1 ECDSA P-384 key" {
    grep -F 'ecdsa-sha2-nistp384 AAAAE2VjZHNhLXNoYTItbmlzdHAzODQAAAAIbmlzdHAzODQAAABhBMHAvn1tF9fmHYG+gFxpfulCu+RdMLDhWWmBeBRkz+bOA1Yt5DRdWA3yXYyio7ORrYJDjBTaiS06QQ3Q+uvBbWoRRyYCp/88GkiMv7n08Z/j41t3BK1OXORy/prJV1jqIA== mikhail@Snapdragon1' "$MODULE"
}
