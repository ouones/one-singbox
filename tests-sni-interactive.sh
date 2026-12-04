#!/usr/bin/env bash
# Offline black-box tests for the interactive 3-option REALITY SNI picker
# (#140): interactive add of REALITY / HTTP2-REALITY nodes, interactive SNI
# changes, quad-check warnings, speed-test fallback, cancellation, and the
# unchanged CLI / explicit-SNI paths.
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
CORE_FILE="$repo_root/src/core.sh"
workdir=$(mktemp -d "${TMPDIR:-/tmp}/one-singbox-sni-interactive.XXXXXX")
cleanup() { rm -rf "$workdir"; }
trap cleanup EXIT

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

pass() {
    echo "PASS: $*"
}

fake_bin="$workdir/bin"
mkdir -p "$fake_bin"

cat >"$fake_bin/wget" <<'FAKE_WGET'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_WGET_LOG"
for arg in "$@"; do
    case $arg in
    --help)
        cat <<'HELP'
GNU Wget 1.21.3 built on linux-gnu.
  --max-redirect=NUMBER   maximum redirects
HELP
        exit 0
        ;;
    esac
done
url=
for arg in "$@"; do
    case $arg in
    http://* | https://*) url=$arg ;;
    esac
done
case $url in
*my.ippure.com/v1/info*)
    printf '%s' "${TEST_PRIMARY_RESPONSE-}"
    exit "${TEST_PRIMARY_EXIT:-0}"
    ;;
*ipinfo.io/country*)
    printf '%s' "${TEST_FALLBACK_RESPONSE-}"
    exit "${TEST_FALLBACK_EXIT:-0}"
    ;;
*api.globalping.io/v1/measurements*)
    if [[ " $* " == *' --post-data='* ]]; then
        body=
        for arg in "$@"; do
            case $arg in
            --post-data=*) body=${arg#--post-data=} ;;
            esac
        done
        case $body in
        *"${TEST_RISKY_DOMAIN:-__none__}"*) printf '%s' '{"id":"risky-id"}' ;;
        *) printf '%s' '{"id":"safe-id"}' ;;
        esac
        exit 0
    fi
    case $url in
    */measurements/risky-id) printf '%s' '{"status":"finished","results":[{"result":{"status":"finished","statusCode":200,"resolvedAddress":"203.0.113.9"}}]}' ;;
    *) printf '%s' '{"status":"finished","results":[{"result":{"status":"finished","statusCode":200,"resolvedAddress":"198.51.100.7"}}]}' ;;
    esac
    exit 0
    ;;
*ipinfo.io/203.0.113.9/country*)
    printf 'CN'
    exit 0
    ;;
*ipinfo.io/*)
    printf 'US'
    exit 0
    ;;
esac
host=${url#https://}
host=${host%%/*}
case " ${TEST_HEAD_FAIL_HOSTS:-} " in
*" $host "*) exit 4 ;;
esac
printf '  HTTP/1.1 200 OK\n' >&2
case " ${TEST_EDGE_HEADER_HOSTS:-} " in
*" $host "*)
    printf '  %b\n' "${TEST_EDGE_HEADER_LINES:-}" >&2
    exit 0
    ;;
esac
printf '  Server: nginx\n' >&2
exit 0
FAKE_WGET

cat >"$fake_bin/openssl" <<'FAKE_OPENSSL'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_OPENSSL_LOG"
host=
previous=
for arg in "$@"; do
    [[ $previous == -connect ]] && host=${arg%:*}
    previous=$arg
done
case " ${TEST_TLS_ALLOW_HOSTS:-} " in
*" $host "*) ;;
*) printf 'connect: Connection refused\n' >&2; exit 1 ;;
esac
delay=${TEST_TLS_DELAY_MS:-3}
case " ${TEST_TLS_SLOW_HOSTS:-} " in
*" $host "*) delay=${TEST_TLS_SLOW_DELAY_MS:-40} ;;
esac
/usr/bin/sleep "$(printf '0.%03d' "$delay")"
case " ${TEST_TLS12_HOSTS:-} " in
*" $host "*)
    printf 'Protocol  : TLSv1.2\nALPN protocol: h2\n'
    exit 0
    ;;
esac
printf 'Protocol  : TLSv1.3\n'
case " ${TEST_TLS_NO_ALPN_HOSTS:-} " in
*" $host "*) exit 0 ;;
esac
printf 'ALPN protocol: h2\n'
exit 0
FAKE_OPENSSL

cat >"$fake_bin/timeout" <<'FAKE_TIMEOUT'
#!/usr/bin/env bash
printf '%s\n' "$1" >>"$FAKE_TIMEOUT_LOG"
[[ ${TEST_TIMEOUT_URL:-} && $* == *"$TEST_TIMEOUT_URL"* ]] && exit 124
exec /usr/bin/timeout "$@"
FAKE_TIMEOUT

cat >"$fake_bin/shuf" <<'FAKE_SHUF'
#!/usr/bin/env bash
printf '1\n'
FAKE_SHUF

cat >"$fake_bin/sing-box" <<'FAKE_SINGBOX'
#!/usr/bin/env bash
case ${1:-} in
generate)
    case ${2:-} in
    reality-keypair)
        printf 'Private key: private-key-value\nPublic key: public-key-value\n'
        ;;
    rand)
        printf 'generated-value\n'
        ;;
    esac
    ;;
check)
    exit 0
    ;;
esac
exit 0
FAKE_SINGBOX

cat >"$fake_bin/systemctl" <<'FAKE_SYSTEMCTL'
#!/usr/bin/env bash
[[ ${1:-} == show ]] && printf '4321\n'
exit 0
FAKE_SYSTEMCTL

cat >"$fake_bin/sleep" <<'FAKE_SLEEP'
#!/usr/bin/env bash
exit 0
FAKE_SLEEP

chmod +x "$fake_bin"/*

# Fake behaviour knobs are exported so the per-case runner sees them.
export TEST_PRIMARY_RESPONSE='{"countryCode":"US","city":"San Jose"}'
export TEST_FALLBACK_RESPONSE='{"country":"US"}'
export TEST_TLS_ALLOW_HOSTS= TEST_TLS_SLOW_HOSTS= TEST_TLS12_HOSTS= TEST_TLS_NO_ALPN_HOSTS=
export TEST_TLS_DELAY_MS=3 TEST_TLS_SLOW_DELAY_MS=40
export TEST_HEAD_FAIL_HOSTS= TEST_EDGE_HEADER_HOSTS= TEST_EDGE_HEADER_LINES=
export TEST_RISKY_DOMAIN=

write_fixture() {
    local conf=$1
    cat >"$conf/VLESS-REALITY-12345.json" <<'EOF'
{"inbounds":[{"tag":"VLESS-REALITY-12345.json","type":"vless","listen":"::","listen_port":12345,"users":[{"uuid":"11111111-1111-1111-1111-111111111111","flow":"xtls-rprx-vision"}],"tls":{"enabled":true,"server_name":"old.example.com","reality":{"enabled":true,"handshake":{"server":"old.example.com","server_port":443},"private_key":"private-key-value","short_id":[""]}}}],"outbounds":[{"type":"direct"},{"tag":"public_key_public-key-value"}]}
EOF
    jq -n '{node_name:"KeptName",entry_addr:"edge.example.com",outbound_mode:"V4优先",note:"keep note",custom:"preserve"}' \
        >"$conf/.quan-meta/VLESS-REALITY-12345.json.meta.json"
    cat >"$conf/VLESS-REALITY-23456.json" <<'EOF'
{"inbounds":[{"tag":"VLESS-REALITY-23456.json","type":"vless","listen":"::","listen_port":23456,"users":[{"uuid":"22222222-2222-2222-2222-222222222222","flow":"xtls-rprx-vision"}],"tls":{"enabled":true,"server_name":"other.example.com","reality":{"enabled":true,"handshake":{"server":"other.example.com","server_port":443},"private_key":"other-private-key","short_id":[""]}}}],"outbounds":[{"type":"direct"}]}
EOF
    jq -n '{node_name:"OtherNode",custom:"keep"}' \
        >"$conf/.quan-meta/VLESS-REALITY-23456.json.meta.json"
}

cat >"$workdir/runner.sh" <<'RUNNER'
set -o pipefail
source "$CORE_FILE"
_sni_local_sample_size=0
_sni_global_sample_size=0
is_sh_dir=$TEST_SH_DIR
is_core_dir="$CASE_DIR/core"
is_conf_dir="$CASE_DIR/conf"
is_config_json="$CASE_DIR/config.json"
is_core_bin="$TEST_FAKE_BIN/sing-box"
is_core_ver=1.14.0
is_dont_show_info=1
is_no_manage_msg=1
is_dont_get_ip=1
is_main_start=
port=12345
ip=203.0.113.10
export ip
FAKE_WGET_LOG="$CASE_DIR/wget.log"
FAKE_OPENSSL_LOG="$CASE_DIR/openssl.log"
FAKE_TIMEOUT_LOG="$CASE_DIR/timeout.log"
export FAKE_WGET_LOG FAKE_OPENSSL_LOG FAKE_TIMEOUT_LOG
is_port_used() { return 1; }
node_port_used() { return 1; }
get_ip() { :; }
manage() { :; }
manage_restart_checked() {
    printf 'checked\n' >>"$CASE_DIR/restart.log"
    return 0
}
manage_restart_confirmed() {
    printf 'confirmed\n' >>"$CASE_DIR/restart.log"
    return 0
}
sync_runtime_node_outbound_modes() { return 0; }
case ${TEST_SCENARIO:-} in
add-rh2-*)
    is_main_start=1
    main add rh2
    ;;
add-* | warn-* | speedtest-*)
    is_main_start=1
    main add reality
    ;;
change-auto | change-manual | change-quick | change-cancel)
    main change VLESS-REALITY-12345.json sni
    ;;
cli-explicit)
    main add reality 12345 11111111-1111-1111-1111-111111111111 example.com || exit 1
    main change VLESS-REALITY-12345.json sni explicit.example.com
    ;;
cli-auto)
    main add reality 12345 11111111-1111-1111-1111-111111111111
    ;;
*)
    echo "unknown scenario $TEST_SCENARIO" >&2
    exit 1
    ;;
esac
RUNNER

CASE_DIR=
CASE_STATUS=0

run_case() {
    local scenario=$1 input=$2
    CASE_DIR="$workdir/case-$scenario"
    rm -rf "$CASE_DIR"
    mkdir -p "$CASE_DIR/conf/.quan-meta" "$CASE_DIR/core"
    : >"$CASE_DIR/wget.log"
    : >"$CASE_DIR/openssl.log"
    : >"$CASE_DIR/timeout.log"
    printf '%s\n' '{"dns":{},"route":{"default_domain_resolver":"local"},"outbounds":[{"tag":"direct","type":"direct"}]}' \
        >"$CASE_DIR/config.json"
    case $scenario in
    change-*)
        write_fixture "$CASE_DIR/conf"
        cp "$CASE_DIR/conf/VLESS-REALITY-23456.json" "$CASE_DIR/other-node.before"
        cp "$CASE_DIR/conf/.quan-meta/VLESS-REALITY-23456.json.meta.json" "$CASE_DIR/other-meta.before"
        ;;
    esac
    printf '%s' "$input" >"$CASE_DIR/input"
    set +e
    CASE_DIR="$CASE_DIR" TEST_SCENARIO="$scenario" \
    TEST_GLOBAL_POOL_OVERRIDE="${TEST_GLOBAL_POOL_OVERRIDE-}" \
    TEST_SH_DIR="$repo_root" TEST_FAKE_BIN="$fake_bin" CORE_FILE="$CORE_FILE" \
    PATH="$fake_bin:$PATH" bash "$workdir/runner.sh" <"$CASE_DIR/input" >"$CASE_DIR/output" 2>&1
    CASE_STATUS=$?
    set -e
}

assert_status() {
    local expected=$1
    [[ $CASE_STATUS == "$expected" ]] || {
        cat "$CASE_DIR/output" >&2
        fail "$(basename "$CASE_DIR") expected status $expected, got $CASE_STATUS"
    }
}

assert_output() {
    local needle=$1
    grep -Fq -- "$needle" "$CASE_DIR/output" || {
        cat "$CASE_DIR/output" >&2
        fail "$(basename "$CASE_DIR") output missing: $needle"
    }
}

assert_sni() {
    local file=$1 expected=$2
    [[ -f $file ]] || fail "$(basename "$CASE_DIR") missing config $file"
    [[ $(jq -r '.inbounds[0].tls.server_name' "$file") == "$expected" ]] || {
        cat "$CASE_DIR/output" >&2
        fail "$(basename "$CASE_DIR") server_name is not $expected"
    }
    [[ $(jq -r '.inbounds[0].tls.reality.handshake.server' "$file") == "$expected" ]] \
        || fail "$(basename "$CASE_DIR") handshake server is not $expected"
    [[ $(jq -r '.inbounds[0].tls.reality.handshake.server_port' "$file") == 443 ]] \
        || fail "$(basename "$CASE_DIR") handshake port is not 443"
}

assert_no_network() {
    [[ ! -s $CASE_DIR/wget.log ]] || fail "$(basename "$CASE_DIR") made wget requests"
    [[ ! -s $CASE_DIR/openssl.log ]] || fail "$(basename "$CASE_DIR") made TLS probes"
}

assert_restarts() {
    local expected=$1 count=0
    [[ -f $CASE_DIR/restart.log ]] && count=$(wc -l <"$CASE_DIR/restart.log")
    [[ $count == "$expected" ]] || fail "$(basename "$CASE_DIR") expected $expected restarts, got $count"
}

assert_preserved() {
    local conf=$1
    jq -e '.inbounds[0].users[0].uuid == "11111111-1111-1111-1111-111111111111" and
           .inbounds[0].tag == "VLESS-REALITY-12345.json" and
           .inbounds[0].tls.reality.private_key == "private-key-value" and
           .outbounds[1].tag == "public_key_public-key-value"' \
        "$conf/VLESS-REALITY-12345.json" >/dev/null \
        || fail "$(basename "$CASE_DIR") changed UUID, tag, or private key"
    jq -e '.node_name == "KeptName" and .entry_addr == "edge.example.com" and
           .outbound_mode == "V4优先" and .note == "keep note" and .custom == "preserve"' \
        "$conf/.quan-meta/VLESS-REALITY-12345.json.meta.json" >/dev/null \
        || fail "$(basename "$CASE_DIR") changed node metadata"
    cmp -s "$CASE_DIR/other-node.before" "$conf/VLESS-REALITY-23456.json" \
        || fail "$(basename "$CASE_DIR") changed another node"
    cmp -s "$CASE_DIR/other-meta.before" "$conf/.quan-meta/VLESS-REALITY-23456.json.meta.json" \
        || fail "$(basename "$CASE_DIR") changed another node's metadata"
}

# --- Option 1: automatic speed test + quad check ---------------------------
TEST_TLS_ALLOW_HOSTS='historysanjose.org www.vta.org'
TEST_TLS_SLOW_HOSTS='www.vta.org'
run_case add-auto-number $'my-node\n\n1\n2\n'
assert_status 0
assert_sni "$CASE_DIR/conf/VLESS-REALITY-12345.json" www.vta.org
assert_output '当前地区本土推荐'
assert_output '全球通用兜底池'
assert_output 'SNI 四重体检: www.vta.org'
assert_restarts 1
[[ $(jq -r '.node_name' "$CASE_DIR/conf/.quan-meta/VLESS-REALITY-12345.json.meta.json") == my-node ]] \
    || fail "auto add did not save the node name"
history_line=$(grep -n 'historysanjose.org' "$CASE_DIR/output" | head -1 | cut -d: -f1 || true)
vta_line=$(grep -n 'www.vta.org' "$CASE_DIR/output" | head -1 | cut -d: -f1 || true)
[[ $history_line -lt $vta_line ]] || fail "candidates are not sorted by RTT ascending"
pass 'interactive REALITY add: option 1 numbered selection'

# --- Option 1 with HTTP2-REALITY and Enter default -------------------------
TEST_TLS_ALLOW_HOSTS='historysanjose.org'
TEST_TLS_SLOW_HOSTS=
run_case add-rh2-auto $'rh2-node\n\n1\n\n'
assert_status 0
assert_sni "$CASE_DIR/conf/VLESS-HTTP2-REALITY-12345.json" historysanjose.org
[[ $(jq -r '.inbounds[0].transport.type' "$CASE_DIR/conf/VLESS-HTTP2-REALITY-12345.json") == http ]] \
    || fail "HTTP2-REALITY node missing http transport"
assert_restarts 1
pass 'interactive HTTP2-REALITY add: Enter picks candidate 1'

# --- Option 2 on HTTP2-REALITY: manual domain with quad check --------------
TEST_TLS_ALLOW_HOSTS='rh2.example.com'
run_case add-rh2-manual $'rh2-manual\n\n2\nhttps://Rh2.Example.com:8443/path\n'
assert_status 0
assert_sni "$CASE_DIR/conf/VLESS-HTTP2-REALITY-12345.json" rh2.example.com
[[ $(jq -r '.inbounds[0].transport.type' "$CASE_DIR/conf/VLESS-HTTP2-REALITY-12345.json") == http ]] \
    || fail "manual HTTP2-REALITY node missing http transport"
assert_restarts 1
pass 'interactive HTTP2-REALITY add: option 2 sanitizes manual domain'

# --- Option 3 on HTTP2-REALITY: quick default, no probes -------------------
run_case add-rh2-quick $'rh2-quick\n\n3\n'
assert_status 0
assert_sni "$CASE_DIR/conf/VLESS-HTTP2-REALITY-12345.json" www.kit.edu
assert_no_network
assert_restarts 1
pass 'interactive HTTP2-REALITY add: option 3 skips all probes'

# --- Option 2: sanitized manual domain + quad check ------------------------
TEST_TLS_ALLOW_HOSTS='good.example.com'
run_case add-manual $'manual-node\n\n2\nbad_domain\nhttps://Good.Example.com:8443/path?q=1\n'
assert_status 0
assert_sni "$CASE_DIR/conf/VLESS-REALITY-12345.json" good.example.com
assert_output '域名格式无效'
assert_output 'SNI 四重体检: good.example.com'
assert_restarts 1
pass 'interactive add: manual domain sanitized, invalid input re-prompts'

# --- Quad-check warning: edge platform warning, default N re-selects ----
TEST_TLS_ALLOW_HOSTS='edge.example.com safe.example.com'
TEST_EDGE_HEADER_HOSTS='edge.example.com'
TEST_EDGE_HEADER_LINES='cf-ray: fake-ray-id'
run_case add-edge-warn $'edge-node\n\n2\nedge.example.com\n\n2\nsafe.example.com\n'
assert_status 0
assert_sni "$CASE_DIR/conf/VLESS-REALITY-12345.json" safe.example.com
assert_output '非公共 CDN / 云边缘: 告警'
assert_output 'Cloudflare'
assert_output '已放弃该域名，请重新选择。'
assert_restarts 1
TEST_EDGE_HEADER_HOSTS= TEST_EDGE_HEADER_LINES=
pass 'quad-check warning: Cloudflare edge re-selects, then accepts a safe domain'

# --- Quad-check warning: edge platform force-use -------------------------
TEST_TLS_ALLOW_HOSTS='fastly.example.com'
TEST_EDGE_HEADER_HOSTS='fastly.example.com'
TEST_EDGE_HEADER_LINES='X-Fastly-Request-ID: fake-id'
run_case add-edge-force $'force-edge\n\n2\nfastly.example.com\ny\n'
assert_status 0
assert_sni "$CASE_DIR/conf/VLESS-REALITY-12345.json" fastly.example.com
assert_output 'Fastly'
assert_output '已强制使用 SNI 域名'
assert_restarts 1
TEST_EDGE_HEADER_HOSTS= TEST_EDGE_HEADER_LINES=
pass 'quad-check warning: Fastly edge force-used with explicit y'

# --- Quad-check warning: edge platform then 0 cancels -------------------
TEST_TLS_ALLOW_HOSTS='cancel.example.com'
TEST_EDGE_HEADER_HOSTS='cancel.example.com'
TEST_EDGE_HEADER_LINES='Server: AmazonS3'
run_case add-edge-cancel $'cancel-edge\n\n2\ncancel.example.com\n\n0\n'
assert_status 2
[[ ! -e $CASE_DIR/conf/VLESS-REALITY-12345.json ]] || fail "edge cancel wrote a config file"
[[ ! -e $CASE_DIR/restart.log ]] || fail "edge cancel restarted sing-box"
assert_output 'AWS 边缘托管'
assert_output '已取消 SNI 选择，未改动任何配置。'
TEST_EDGE_HEADER_HOSTS= TEST_EDGE_HEADER_LINES=
pass 'quad-check warning: edge platform then 0 cancels without writing config'

# --- Option 3: quick default, no probes ------------------------------------
run_case add-quick $'quick-node\n\n3\n'
assert_status 0
assert_sni "$CASE_DIR/conf/VLESS-REALITY-12345.json" www.kit.edu
assert_no_network
assert_restarts 1
pass 'interactive add: quick default skips speed test and quad check'

# --- 0 cancels without writing or restarting -------------------------------
run_case add-cancel $'cancel-node\n\n0\n'
assert_status 2
[[ ! -e $CASE_DIR/conf/VLESS-REALITY-12345.json ]] || fail "cancel wrote a config file"
[[ ! -e $CASE_DIR/restart.log ]] || fail "cancel restarted sing-box"
assert_output '已取消 SNI 选择，未改动任何配置。'
pass 'interactive add: 0 returns without writing config or restarting'

# --- Quad-check warning: default N returns to selection --------------------
TEST_RISKY_DOMAIN='historysanjose.org'
TEST_TLS_ALLOW_HOSTS='historysanjose.org www.vta.org safe.example.com'
TEST_TLS_SLOW_HOSTS='www.vta.org'
run_case warn-default $'warn-node\n\n1\n\n\n2\nsafe.example.com\n'
assert_status 0
assert_sni "$CASE_DIR/conf/VLESS-REALITY-12345.json" safe.example.com
assert_output '该域名存在风险'
assert_output '仍要强制使用该域名吗？[y/N]'
assert_output '已放弃该域名，请重新选择。'
assert_restarts 1
pass 'quad-check warning: default N re-selects, then manual domain accepted'

# --- Quad-check warning: explicit y force-uses ----------------------------
TEST_TLS_ALLOW_HOSTS='historysanjose.org'
TEST_TLS_SLOW_HOSTS=
run_case warn-force $'force-node\n\n1\n\ny\n'
assert_status 0
assert_sni "$CASE_DIR/conf/VLESS-REALITY-12345.json" historysanjose.org
assert_output '已强制使用 SNI 域名'
assert_restarts 1
TEST_RISKY_DOMAIN=
pass 'quad-check warning: explicit y force-uses the risky domain'

# --- Speed test all fail: fall back to the default overseas domain --------
TEST_TLS_ALLOW_HOSTS=
run_case speedtest-default $'fail-node\n\n1\n1\ny\n'
assert_status 0
assert_sni "$CASE_DIR/conf/VLESS-REALITY-12345.json" www.kit.edu
assert_output '本地快筛未找到可用域名'
assert_restarts 1
pass 'speed test all fail: fallback to default overseas domain'

# --- Speed test all fail: fall back to manual input -----------------------
TEST_TLS_ALLOW_HOSTS='fallback.example.com'
TEST_TLS_SLOW_HOSTS=
run_case speedtest-manual $'fail-node\n\n1\n2\nfallback.example.com\n'
assert_status 0
assert_sni "$CASE_DIR/conf/VLESS-REALITY-12345.json" fallback.example.com
assert_output '本地快筛未找到可用域名'
assert_restarts 1
pass 'speed test all fail: fallback to manual domain input'

# --- Existing REALITY node SNI change: option 1 ---------------------------
TEST_TLS_ALLOW_HOSTS='historysanjose.org www.vta.org'
TEST_TLS_SLOW_HOSTS='www.vta.org'
run_case change-auto $'1\n2\n'
assert_status 0
assert_sni "$CASE_DIR/conf/VLESS-REALITY-12345.json" www.vta.org
assert_preserved "$CASE_DIR/conf"
assert_restarts 1
pass 'change existing REALITY SNI: option 1 preserves identity and metadata'

# --- Existing REALITY node SNI change: option 2 ---------------------------
TEST_TLS_ALLOW_HOSTS='new.example.com'
TEST_TLS_SLOW_HOSTS=
run_case change-manual $'2\nnew.example.com\n'
assert_status 0
assert_sni "$CASE_DIR/conf/VLESS-REALITY-12345.json" new.example.com
assert_preserved "$CASE_DIR/conf"
assert_restarts 1
pass 'change existing REALITY SNI: manual option preserves identity and metadata'

# --- Existing REALITY node SNI change: option 3 ---------------------------
run_case change-quick $'3\n'
assert_status 0
assert_sni "$CASE_DIR/conf/VLESS-REALITY-12345.json" www.kit.edu
assert_preserved "$CASE_DIR/conf"
assert_no_network
assert_restarts 1
pass 'change existing REALITY SNI: option 3 uses default without probes'

# --- Existing REALITY node SNI change: 0 cancels unchanged ----------------
run_case change-cancel $'0\n'
assert_status 2
assert_preserved "$CASE_DIR/conf"
[[ ! -e $CASE_DIR/restart.log ]] || fail "cancelled SNI change restarted sing-box"
pass 'change existing REALITY SNI: 0 leaves config and metadata untouched'

# --- CLI and explicit-SNI paths stay non-interactive and off the network --
run_case cli-explicit ''
assert_status 0
assert_sni "$CASE_DIR/conf/VLESS-REALITY-12345.json" explicit.example.com
assert_no_network
assert_restarts 2
pass 'CLI explicit-SNI add and change make no network requests'

TEST_TLS_ALLOW_HOSTS='historysanjose.org'
TEST_TLS_SLOW_HOSTS=
run_case cli-auto ''
assert_status 0
assert_sni "$CASE_DIR/conf/VLESS-REALITY-12345.json" historysanjose.org
[[ -s $CASE_DIR/wget.log ]] || fail "CLI auto selection skipped location lookup"
[[ -s $CASE_DIR/openssl.log ]] || fail "CLI auto selection skipped TLS probes"
pass 'CLI automatic SNI selection still uses the non-interactive fast screen'

echo 'ALL SNI INTERACTIVE TESTS PASSED'
