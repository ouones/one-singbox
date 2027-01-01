#!/usr/bin/env bash
set -o pipefail

. "$(dirname "$0")/tests-common.sh"
init_test_env

setup_entry_fixture() {
    local case_name=$1
    local with_caddy=${2:-0}
    local legacy_caddy=${3:-0}
    local case_dir="$workdir/$case_name"
    local root="$case_dir/root"
    local sh_dir="$root/etc/sing-box/sh"
    local entry="$sh_dir/sing-box.sh"

    setup_entry_install "$repo_root" "$root" "$case_dir/bin"

    printf '{"log":{"level":"info"},"outbounds":[{"tag":"direct","type":"direct"}]}\n' >"$root/etc/sing-box/config.json"

    cat >"$root/etc/sing-box/bin/sing-box" <<'FAKE_CORE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${TEST_CORE_LOG:?}"
case $1 in
version) printf 'sing-box version 1.14.4\n' ;;
generate)
    if [[ $2 == tls-keypair ]]; then
        printf '-----BEGIN PRIVATE KEY-----\nfake\n-----END PRIVATE KEY-----\n'
        printf '-----BEGIN CERTIFICATE-----\nfake\n-----END CERTIFICATE-----\n'
    elif [[ $2 == reality-keypair ]]; then
        printf 'Private key: priv\nPublic key: pub\n'
    elif [[ $2 == uuid ]]; then
        printf '11111111-1111-1111-1111-111111111111\n'
    fi
    ;;
check) exit 0 ;;
esac
exit 0
FAKE_CORE
    chmod +x "$root/etc/sing-box/bin/sing-box"

    cat >"$case_dir/bin/systemctl" <<'FAKE_SYSTEMCTL'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${TEST_SYS_LOG:?}"
case $1 in
show)
    printf '4321\n'
    ;;
is-active)
    [[ $2 == --quiet ]] && exit 0
    printf 'active\n'
    ;;
esac
exit 0
FAKE_SYSTEMCTL
    chmod +x "$case_dir/bin/systemctl"

    cat >"$case_dir/bin/wget" <<'FAKE_WGET'
#!/usr/bin/env bash
if [[ -n ${TEST_WGET_ARGS_LOG:-} ]]; then
    printf 'CALL\n' >>"$TEST_WGET_ARGS_LOG"
    for arg in "$@"; do
        printf 'ARG:%s\n' "$arg" >>"$TEST_WGET_ARGS_LOG"
    done
fi
if [[ $* == *cdn-cgi/trace* ]]; then
    printf 'ip=203.0.113.10\n'
elif [[ $* == *dns-query* ]]; then
    printf '{"Answer":[{"data":"203.0.113.10"}]}\n'
elif [[ $* == */releases/latest* ]]; then
    printf '{"tag_name":"v1.14.4"}\n'
else
    out=
    while (($#)); do
        if [[ $1 == -O ]]; then
            out=$2
            shift 2
        else
            shift
        fi
    done
    if [[ $out ]]; then
        printf 'downloaded\n' >"$out"
    fi
fi
exit 0
FAKE_WGET
    chmod +x "$case_dir/bin/wget"

    if [[ $with_caddy == 1 ]]; then
        mkdir -p "$root/etc/caddy"
        if [[ $legacy_caddy == 1 ]]; then
            mkdir -p "$root/etc/caddy/233boy"
        fi
        cat >"$root/etc/caddy/Caddyfile" <<'CADDYFILE'
{
  admin off
  http_port 80
  https_port 443
}
CADDYFILE
        cat >"$case_dir/bin/caddy" <<'FAKE_CADDY'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${TEST_CADDY_LOG:?}"
printf 'v2.7.6\n'
FAKE_CADDY
        chmod +x "$case_dir/bin/caddy"
        cat >"$case_dir/bin/pgrep" <<'FAKE_PGREP'
#!/usr/bin/env bash
printf '12345\n'
FAKE_PGREP
        chmod +x "$case_dir/bin/pgrep"
    fi

    printf '%s\n' "$case_dir"
}

run_case_env() {
    local case_dir=$1
    shift 1
    local root="$case_dir/root"
    local entry="$root/etc/sing-box/sh/sing-box.sh"
    : >"$case_dir/core.log"
    : >"$case_dir/sys.log"
    : >"$case_dir/caddy.log"
    : >"$case_dir/wget.log"
    TEST_CORE_LOG="$case_dir/core.log" \
        TEST_SYS_LOG="$case_dir/sys.log" \
        TEST_CADDY_LOG="$case_dir/caddy.log" \
        TEST_WGET_ARGS_LOG="$case_dir/wget.log" \
        PATH="$case_dir/bin:$PATH" \
        bash "$entry" "$@"
}

# 1. Cold-start probe optimization: help / ip / relay list / version / status / main
case_no_caddy=$(setup_entry_fixture no-caddy 0 0)
case_caddy=$(setup_entry_fixture with-caddy 1 0)

out=$(run_case_env "$case_caddy" help 2>&1) || fail "entry help failed: $out"
[[ $out == *'Usage: sing-box'* ]] || fail "entry help missing usage: $out"
[[ ! -s $case_caddy/sys.log ]] || fail "entry help must not probe systemctl: $(<"$case_caddy/sys.log")"
[[ $(grep -c '^version$' "$case_caddy/core.log") -eq 0 ]] || fail "entry help must not query sing-box version: $(<"$case_caddy/core.log")"
[[ ! -e $case_caddy/root/etc/sing-box/bin/tls.cer && ! -e $case_caddy/root/etc/sing-box/log-limit-mb ]] \
    || fail "entry help must not create tls.cer or log-limit-mb"
[[ ! -s $case_caddy/caddy.log ]] || fail "entry help must not query Caddy: $(<"$case_caddy/caddy.log")"

out=$(run_case_env "$case_caddy" ip 2>&1) || fail "entry ip failed: $out"
[[ $out == *'203.0.113.10'* ]] || fail "entry ip output unexpected: $out"
[[ ! -s $case_caddy/sys.log ]] || fail "entry ip must not probe systemctl: $(<"$case_caddy/sys.log")"
[[ $(grep -c '^version$' "$case_caddy/core.log") -eq 0 ]] || fail "entry ip must not query sing-box version: $(<"$case_caddy/core.log")"
[[ ! -s $case_caddy/caddy.log ]] || fail "entry ip must not query Caddy: $(<"$case_caddy/caddy.log")"

out=$(run_case_env "$case_caddy" relay list 2>&1) || fail "entry relay list failed: $out"
[[ $out == *'端口转发'* ]] || fail "entry relay list output unexpected: $out"
[[ ! -s $case_caddy/sys.log ]] || fail "entry relay list must not probe systemctl: $(<"$case_caddy/sys.log")"
[[ $(grep -c '^version$' "$case_caddy/core.log") -eq 0 ]] || fail "entry relay list must not query sing-box version: $(<"$case_caddy/core.log")"
[[ ! -s $case_caddy/caddy.log ]] || fail "entry relay list must not query Caddy: $(<"$case_caddy/caddy.log")"

out=$(run_case_env "$case_no_caddy" version 2>&1) || fail "entry version (no caddy) failed: $out"
[[ $out == *'sing-box 1.14.4'* ]] || fail "entry version (no caddy) missing version: $out"
[[ $(grep -c '^version$' "$case_no_caddy/core.log") -eq 1 ]] || fail "entry version (no caddy) must query sing-box version exactly once: $(<"$case_no_caddy/core.log")"
[[ ! -s $case_no_caddy/sys.log ]] || fail "entry version (no caddy) must not call systemctl: $(<"$case_no_caddy/sys.log")"

out=$(run_case_env "$case_caddy" version 2>&1) || fail "entry version (with caddy) failed: $out"
[[ $out == *'sing-box 1.14.4'* && $out == *'one-singbox script'* ]] || fail "entry version (with caddy) missing versions: $out"
[[ $out != *'Caddy'* ]] || fail "entry version must not display Caddy: $out"
[[ $(grep -c '^version$' "$case_caddy/core.log") -eq 1 ]] || fail "entry version (with caddy) must query sing-box version exactly once: $(<"$case_caddy/core.log")"
[[ ! -s $case_caddy/sys.log ]] || fail "entry version must not probe systemctl: $(<"$case_caddy/sys.log")"
[[ ! -s $case_caddy/caddy.log ]] || fail "entry version must not query Caddy: $(<"$case_caddy/caddy.log")"

out=$(run_case_env "$case_no_caddy" status 2>&1) || fail "entry status (no caddy) failed: $out"
[[ $out == *'sing-box 1.14.4'* && $out == *'运行中'* ]] || fail "entry status (no caddy) output unexpected: $out"
[[ $(grep -c '^version$' "$case_no_caddy/core.log") -eq 1 ]] || fail "entry status (no caddy) must query sing-box version exactly once: $(<"$case_no_caddy/core.log")"
! grep -Fq 'list-units' "$case_no_caddy/sys.log" || fail "entry status (no caddy) must not run systemctl list-units: $(<"$case_no_caddy/sys.log")"

out=$(run_case_env "$case_caddy" status 2>&1) || fail "entry status failed: $out"
[[ $out == *'sing-box 1.14.4'* && $out == *'运行中'* ]] || fail "entry status output unexpected: $out"
[[ $out != *'Caddy'* ]] || fail "entry status must not display Caddy: $out"
[[ $(grep -c '^version$' "$case_caddy/core.log") -eq 1 ]] || fail "entry status must query sing-box version exactly once: $(<"$case_caddy/core.log")"
[[ ! -s $case_caddy/caddy.log ]] || fail "entry status must not query Caddy: $(<"$case_caddy/caddy.log")"
! grep -Fq 'list-units' "$case_caddy/sys.log" || fail "entry status must not run systemctl list-units: $(<"$case_caddy/sys.log")"
! grep -Fq 'caddy.service' "$case_caddy/sys.log" || fail "entry status must not probe caddy.service: $(<"$case_caddy/sys.log")"

out=$(printf '0\n' | run_case_env "$case_caddy" 2>&1) || fail "entry main menu failed: $out"
[[ $out == *'sing-box 内核：1.14.4'* ]] || fail "entry main menu missing core version: $out"
[[ $out != *'Caddy'* ]] || fail "entry main menu must not display Caddy: $out"
[[ $(grep -c '^version$' "$case_caddy/core.log") -eq 1 ]] || fail "entry main menu must query sing-box version exactly once: $(<"$case_caddy/core.log")"
[[ ! -s $case_caddy/caddy.log ]] || fail "entry main menu must not query Caddy: $(<"$case_caddy/caddy.log")"
! grep -Fq 'list-units' "$case_caddy/sys.log" || fail "entry main menu must not run systemctl list-units: $(<"$case_caddy/sys.log")"

# 2. External-frontend add leaves existing Caddy directories untouched and skips DNS probing.
case_legacy_caddy=$(setup_entry_fixture legacy-caddy 1 1)
legacy_caddyfile_before=$(cat "$case_legacy_caddy/root/etc/caddy/Caddyfile")
out=$(run_case_env "$case_legacy_caddy" add wss legacy.example.com 11111111-1111-1111-1111-111111111111 /ws 2>&1) \
    || fail "entry add wss with legacy 233boy caddy dir failed: $out"
legacy_node=$(find "$case_legacy_caddy/root/etc/sing-box/conf" -maxdepth 1 -name 'VMess-WS-TLS-*.json' -print -quit)
[[ $legacy_node && $(jq -r '.inbounds[0].listen' "$legacy_node") == '127.0.0.1' ]] \
    || fail "entry add wss did not create a loopback external-frontend node: $out"
[[ -z $(find "$case_legacy_caddy/root/etc/caddy" -name '*.conf' -print -quit) ]] \
    || fail "entry add wss wrote Caddy site files under legacy caddy dir: $out"
[[ $(cat "$case_legacy_caddy/root/etc/caddy/Caddyfile") == "$legacy_caddyfile_before" ]] \
    || fail "entry add wss modified the existing Caddyfile"
[[ ! -s $case_legacy_caddy/wget.log ]] \
    || fail "entry add wss ran a DNS probe: $(<"$case_legacy_caddy/wget.log")"
[[ ! -s $case_legacy_caddy/caddy.log ]] \
    || fail "entry add wss queried Caddy: $(<"$case_legacy_caddy/caddy.log")"
! grep -Fq 'restart caddy' "$case_legacy_caddy/sys.log" \
    || fail "entry add wss restarted Caddy: $(<"$case_legacy_caddy/sys.log")"
[[ $out == *'外部前置：请自行维护 Caddy 与域名解析'* ]] \
    || fail "entry add wss did not show the external-frontend notice: $out"

case_modern_caddy=$(setup_entry_fixture modern-caddy 1 0)
modern_caddyfile_before=$(cat "$case_modern_caddy/root/etc/caddy/Caddyfile")
out=$(run_case_env "$case_modern_caddy" add wss modern.example.com 11111111-1111-1111-1111-111111111111 /ws 2>&1) \
    || fail "entry add wss with default one-singbox caddy dir failed: $out"
modern_node=$(find "$case_modern_caddy/root/etc/sing-box/conf" -maxdepth 1 -name 'VMess-WS-TLS-*.json' -print -quit)
[[ $modern_node && $(jq -r '.inbounds[0].listen' "$modern_node") == '127.0.0.1' ]] \
    || fail "entry add wss did not create a loopback external-frontend node: $out"
[[ ! -e $case_modern_caddy/root/etc/caddy/one-singbox ]] \
    || fail "entry add wss created the one-singbox Caddy conf dir"
[[ ! -e $case_modern_caddy/root/etc/caddy/conf.d ]] \
    || fail "entry add wss wrote to the legacy conf.d Caddy dir"
[[ $(cat "$case_modern_caddy/root/etc/caddy/Caddyfile") == "$modern_caddyfile_before" ]] \
    || fail "entry add wss modified the existing Caddyfile"
[[ ! -s $case_modern_caddy/wget.log ]] \
    || fail "entry add wss ran a DNS probe: $(<"$case_modern_caddy/wget.log")"
[[ ! -s $case_modern_caddy/caddy.log ]] \
    || fail "entry add wss queried Caddy: $(<"$case_modern_caddy/caddy.log")"
! grep -Fq 'restart caddy' "$case_modern_caddy/sys.log" \
    || fail "entry add wss restarted Caddy: $(<"$case_modern_caddy/sys.log")"

# 3. Single source of truth: err() honors is_dont_auto_exit via ddel & direct core.sh
case_auto_exit=$(setup_entry_fixture auto-exit 0 0)
cat >"$case_auto_exit/root/etc/sing-box/conf/keep-me.json" <<'JSON'
{"inbounds":[{"tag":"keep-me.json","type":"shadowsocks","listen":"::","listen_port":23001,"method":"aes-128-gcm","password":"p"}]}
JSON
out=$(run_case_env "$case_auto_exit" ddel nonexistent.json keep-me.json 2>&1)
[[ ! -e $case_auto_exit/root/etc/sing-box/conf/keep-me.json ]] \
    || fail "ddel aborted on first missing node because core.sh overwrote err() is_dont_auto_exit handling: $out"
[[ $out == *'nonexistent.json'* ]] || fail "ddel did not report missing node error: $out"

# Direct source src/core.sh (before #123) honors is_dont_auto_exit and _wget quoting with spaces
REPO_ROOT="$repo_root" WORKDIR="$workdir" bash <<'DIRECT' || exit 1
set -o pipefail
fail() { echo "FAIL(direct): $*" >&2; exit 1; }
case_dir="$WORKDIR/direct"
mkdir -p "$case_dir/bin" "$case_dir/space dir"
export WGET_LOG="$case_dir/wget.log"
cat >"$case_dir/bin/wget" <<'FAKE_WGET'
#!/usr/bin/env bash
for arg in "$@"; do
    printf 'ARG:%s\n' "$arg" >>"$WGET_LOG"
done
FAKE_WGET
chmod +x "$case_dir/bin/wget"
PATH="$case_dir/bin:$PATH"
source "$REPO_ROOT/src/core.sh"
is_dont_auto_exit=1
err_out=$(err "non fatal err" 2>&1) || fail "err() exited or failed under is_dont_auto_exit=1"
[[ $err_out == *'non fatal err'* ]] || fail "err() did not print message: $err_out"
_wget -O "$case_dir/space dir/out file.txt" --header="X-Test: one two" "https://example.invalid/a"
grep -Fxq "ARG:$case_dir/space dir/out file.txt" "$WGET_LOG" || fail "_wget split filename with spaces: $(<"$WGET_LOG")"
grep -Fxq 'ARG:--header=X-Test: one two' "$WGET_LOG" || fail "_wget split header with spaces: $(<"$WGET_LOG")"
DIRECT

echo "PASS: tests-init-coldstart"
