#!/usr/bin/env bash
# Regression coverage for mobile SSH clients (ConnectBot-like terminals) that
# send CR line endings: secret and confirmation inputs must not keep a trailing CR.
set -o pipefail

repo_root=$(cd "$(dirname "$0")" && pwd)
workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

output=$(
    REPO_ROOT="$repo_root" WORKDIR="$workdir" bash <<'CASE'
set -o pipefail
source "$REPO_ROOT/src/core.sh"
is_core_dir="$WORKDIR/core"
is_conf_dir="$WORKDIR/conf"
mkdir -p "$is_core_dir" "$is_conf_dir"
is_core_ver=1.50.0
is_core_bin=/bin/true
is_systemd=1
is_openrc=
is_config_json="$WORKDIR/config.json"
printf '{"log":{"level":"info"},"outbounds":[{"tag":"direct","type":"direct"}]}\n' >"$is_config_json"

# Secret input from a ConnectBot-like terminal carrying a trailing CR.
ask string ss_password '输入密码:' <<< $'s3cret-pass\r'
printf 'SECRET:%s\n' "$ss_password"

# Confirmation prompts also accept CR-terminated y.
confirm_action '确认执行' <<< $'y\r'
printf 'CONFIRM:%s\n' "$?"
CASE
) || fail "mobile input flow failed: $output"

[[ $output == *'已设置（输入内容已隐藏）'* ]] || fail "secret input was not accepted: $output"
[[ $output == *'SECRET:s3cret-pass'$'\n'* ]] || fail "secret input kept a trailing CR: $output"
[[ $output != *'s3cret-pass'$'\r'* ]] || fail "secret value contains CR: $output"
[[ $output == *'CONFIRM:0'* ]] || fail "confirmation with CR-terminated y was rejected: $output"

echo 'PASS: mobile SSH CR-terminated form input'
