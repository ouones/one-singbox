#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd "$(dirname "$0")" && pwd)
workdir=$(mktemp -d)
cleanup() { rm -rf "$workdir"; }
trap cleanup EXIT

fake_bin="$workdir/bin"
mkdir -p "$fake_bin"

cat >"$fake_bin/wget" <<'FAKE_WGET'
#!/usr/bin/env bash
if [[ " $* " == *' --help '* ]]; then
  printf 'GNU Wget 1.21.3\n  --max-redirect=NUMBER   maximum number of redirects\n'
  exit 0
fi
printf '%s\n' "$*" >>"$FAKE_WGET_LOG"
printf 'http_proxy=%s https_proxy=%s HTTP_PROXY=%s HTTPS_PROXY=%s ALL_PROXY=%s all_proxy=%s\n' \
  "${http_proxy:-}" "${https_proxy:-}" "${HTTP_PROXY:-}" "${HTTPS_PROXY:-}" "${ALL_PROXY:-}" "${all_proxy:-}" >>"$FAKE_WGET_ENV_LOG"
url=
for arg in "$@"; do
  [[ $arg == http* ]] && url=$arg
done
case $url in
*my.ippure.com/v1/info*)
  printf '%s' "${TEST_PRIMARY_RESPONSE:-}"
  exit "${TEST_PRIMARY_EXIT:-0}"
  ;;
*ipinfo.io/country*)
  printf '%s' "${TEST_FALLBACK_RESPONSE:-}"
  exit "${TEST_FALLBACK_EXIT:-0}"
  ;;
*)
  host=${url#https://}
  host=${host%%/*}
  if [[ " ${TEST_HEAD_FAIL_HOSTS:-} " == *" $host "* ]]; then
    exit 4
  fi
  printf '  HTTP/1.1 200 OK\r\n' >&2
  if [[ " ${TEST_EDGE_HEADER_HOSTS:-} " == *" $host "* ]]; then
    printf '  %b\r\n' "${TEST_EDGE_HEADER_LINES:-}" >&2
  else
    printf '  Server: nginx\r\n' >&2
  fi
  exit 0
  ;;
esac
FAKE_WGET

cat >"$fake_bin/timeout" <<'FAKE_TIMEOUT'
#!/usr/bin/env bash
seconds=$1
shift
printf '%s\n' "$seconds" >>"$TIMEOUT_LOG"
if [[ ${TEST_TIMEOUT_URL:-} && $* == *"$TEST_TIMEOUT_URL"* ]]; then
  exit 124
fi
exec /usr/bin/timeout "$seconds" "$@"
FAKE_TIMEOUT

cat >"$fake_bin/shuf" <<'FAKE_SHUF'
#!/usr/bin/env bash
[[ ${TEST_SHUF_BROKEN:-0} == 1 ]] && exit 127
range=
while (($#)); do
  case $1 in
    -i) range=$2; shift 2 ;;
    *) shift ;;
  esac
done
IFS=- read -r first last <<<"$range"
if [[ ${SHUF_CHOICE:-first} == last ]]; then
  printf '%s\n' "$last"
elif [[ ${SHUF_CHOICE:-first} == middle ]]; then
  printf '%s\n' "$(((first + last) / 2))"
else
  printf '%s\n' "$first"
fi
FAKE_SHUF

cat >"$fake_bin/openssl" <<'FAKE_OPENSSL'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_OPENSSL_LOG"
printf 'http_proxy=%s https_proxy=%s HTTP_PROXY=%s HTTPS_PROXY=%s ALL_PROXY=%s all_proxy=%s\n' \
  "${http_proxy:-}" "${https_proxy:-}" "${HTTP_PROXY:-}" "${HTTPS_PROXY:-}" "${ALL_PROXY:-}" "${all_proxy:-}" >>"$FAKE_OPENSSL_ENV_LOG"
host=
while (($#)); do
  case $1 in
    -connect) host=${2%:*}; shift 2 ;;
    *) shift ;;
  esac
done
delay_ms=${TEST_TLS_DELAY_MS:-3}
if [[ " ${TEST_TLS_SLOW_HOSTS:-} " == *" $host "* ]]; then
  delay_ms=${TEST_TLS_SLOW_DELAY_MS:-40}
fi
printf '%s start %s\n' "$(date +%s%N)" "$host" >>"$FAKE_OPENSSL_TIMING_LOG"
/usr/bin/sleep "$((delay_ms / 1000)).$(printf '%03d' $((delay_ms % 1000)))"
log_end() { printf '%s end %s\n' "$(date +%s%N)" "$host" >>"$FAKE_OPENSSL_TIMING_LOG"; }
if [[ " ${TEST_TLS_FAIL_HOSTS:-} " == *" $host "* ]]; then
  printf 'connect: Connection refused\n' >&2
  log_end
  exit 1
fi
if [[ " ${TEST_TLS12_HOSTS:-} " == *" $host "* ]]; then
  printf 'Protocol  : TLSv1.2\nALPN protocol: h2\n'
  log_end
  exit 0
fi
if [[ " ${TEST_TLS_NO_ALPN_HOSTS:-} " == *" $host "* ]]; then
  printf 'Protocol  : TLSv1.3\n'
  log_end
  exit 0
fi
if [[ " ${TEST_TLS_ALLOW_HOSTS:-} " != *" $host "* ]]; then
  printf 'connect: Connection refused\n' >&2
  log_end
  exit 1
fi
printf 'Protocol  : TLSv1.3\nALPN protocol: h2\n'
log_end
FAKE_OPENSSL

cat >"$fake_bin/sing-box" <<'FAKE_CORE'
#!/usr/bin/env bash
case $1 in
  generate)
    printf 'Private key: private-key-value\nPublic key: public-key-value\n'
    ;;
  check)
    exit 0
    ;;
esac
FAKE_CORE

cat >"$fake_bin/systemctl" <<'FAKE_SYSTEMCTL'
#!/usr/bin/env bash
case $1 in
  show) printf '4321\n' ;;
esac
exit 0
FAKE_SYSTEMCTL

cat >"$fake_bin/sleep" <<'FAKE_SLEEP'
#!/usr/bin/env bash
exit 0
FAKE_SLEEP

chmod +x "$fake_bin"/*

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

run_case() {
  local core_file=$1 scenario=$2 primary_body=$3 fallback_body=$4 expected=$5 choice=${6:-first}
  CORE_FILE="$core_file" TEST_SCENARIO="$scenario" TEST_PRIMARY_BODY="$primary_body" \
    TEST_FALLBACK_BODY="$fallback_body" TEST_EXPECTED="$expected" SHUF_CHOICE="$choice" \
    _sni_local_sample_size=0 _sni_global_sample_size=0 \
    FAKE_CORE="$fake_bin/sing-box" TEST_BIN="$fake_bin" TEST_SH_DIR="$repo_root" \
    PATH="$fake_bin:$PATH" bash <<'CASE'
set -o pipefail

case_dir=$(mktemp -d)
cleanup_case() { rm -rf "$case_dir"; }
trap cleanup_case EXIT
fail() { echo "FAIL(${CORE_FILE##*/} $TEST_SCENARIO): $1" >&2; exit 1; }

export FAKE_WGET_LOG="$case_dir/wget.log"
export FAKE_WGET_ENV_LOG="$case_dir/wget-env.log"
export FAKE_OPENSSL_LOG="$case_dir/openssl.log"
export FAKE_OPENSSL_ENV_LOG="$case_dir/openssl-env.log"
export FAKE_OPENSSL_TIMING_LOG="$case_dir/openssl-timing.log"
export TIMEOUT_LOG="$case_dir/timeout.log"
export TEST_PRIMARY_RESPONSE="${TEST_PRIMARY_BODY:-}"
export TEST_FALLBACK_RESPONSE="${TEST_FALLBACK_BODY:-}"
export TEST_PRIMARY_EXIT=0
export TEST_FALLBACK_EXIT=0
export TEST_TLS_ALLOW_HOSTS=
export TEST_TLS_FAIL_HOSTS=
export TEST_TLS12_HOSTS=
export TEST_TLS_NO_ALPN_HOSTS=
export TEST_TLS_SLOW_HOSTS=
export TEST_TLS_DELAY_MS=3
export TEST_HEAD_FAIL_HOSTS=
export TEST_EDGE_HEADER_HOSTS=
export TEST_EDGE_HEADER_LINES=
export TEST_SHUF_BROKEN=0
export TEST_TIMEOUT_URL=
export TEST_LOCATION_PRIMARY=1
export TEST_LOCATION_FALLBACK=0
export TEST_PROBES=1
export SHUF_CHOICE
export http_proxy=http://script-proxy.invalid
export https_proxy=http://script-proxy.invalid
export HTTP_PROXY=http://script-proxy.invalid
export HTTPS_PROXY=http://script-proxy.invalid
export ALL_PROXY=http://script-proxy.invalid
export all_proxy=http://script-proxy.invalid
: >"$FAKE_WGET_LOG"
: >"$FAKE_WGET_ENV_LOG"
: >"$FAKE_OPENSSL_LOG"
: >"$FAKE_OPENSSL_ENV_LOG"
: >"$FAKE_OPENSSL_TIMING_LOG"
: >"$TIMEOUT_LOG"

case $TEST_SCENARIO in
create-us-san-jose)
  TEST_TLS_ALLOW_HOSTS='historysanjose.org'
  ;;
create-us-los-angeles)
  TEST_TLS_ALLOW_HOSTS='lamag.org'
  ;;
create-us-other-city)
  TEST_TLS_ALLOW_HOSTS='www.ufl.edu'
  ;;
create-us-no-city)
  TEST_TLS_ALLOW_HOSTS='www.unr.edu'
  ;;
create-us-bad-city)
  TEST_TLS_ALLOW_HOSTS='www.washington.edu'
  ;;
create-us-empty-city)
  TEST_TLS_ALLOW_HOSTS='www.virginia.edu'
  ;;
create-us-california)
  TEST_TLS_ALLOW_HOSTS='www.nd.edu'
  ;;
create-non-us-san-jose)
  TEST_TLS_ALLOW_HOSTS='www.kit.edu'
  ;;
create-ca)
  TEST_TLS_ALLOW_HOSTS='www.uwo.ca'
  ;;
create-jp)
  TEST_TLS_ALLOW_HOSTS='www.titech.ac.jp'
  ;;
create-hk)
  TEST_TLS_ALLOW_HOSTS='www.hko.gov.hk'
  ;;
create-sg)
  TEST_TLS_ALLOW_HOSTS='trinitycollege.edu.sg'
  ;;
create-tw)
  TEST_TLS_ALLOW_HOSTS='www.pccu.edu.tw'
  ;;
create-kr)
  TEST_TLS_ALLOW_HOSTS='www.syu.ac.kr'
  ;;
create-gb)
  TEST_TLS_ALLOW_HOSTS='www.strath.ac.uk'
  ;;
create-de)
  TEST_TLS_ALLOW_HOSTS='www.fau.de www.polimi.it'
  TEST_TLS_SLOW_HOSTS='www.fau.de'
  ;;
create-nl)
  TEST_TLS_ALLOW_HOSTS='www.rijksoverheid.nl'
  ;;
create-eu)
  TEST_TLS_ALLOW_HOSTS='www.polimi.it'
  ;;
create-unknown)
  TEST_TLS_ALLOW_HOSTS='www.kit.edu'
  ;;
fallback-primary)
  TEST_PRIMARY_EXIT=8
  TEST_LOCATION_FALLBACK=1
  TEST_TLS_ALLOW_HOSTS='trinitycollege.edu.sg'
  ;;
fallback-invalid-json)
  TEST_LOCATION_FALLBACK=1
  TEST_TLS_ALLOW_HOSTS='www.titech.ac.jp'
  ;;
fallback-missing-country)
  TEST_LOCATION_FALLBACK=1
  TEST_TLS_ALLOW_HOSTS='www.uwo.ca'
  ;;
fallback-bad-type)
  TEST_LOCATION_FALLBACK=1
  TEST_TLS_ALLOW_HOSTS='www.titech.ac.jp'
  ;;
fallback-array)
  TEST_LOCATION_FALLBACK=1
  TEST_TLS_ALLOW_HOSTS='www.uwo.ca'
  ;;
fallback-timeout)
  TEST_TIMEOUT_URL='my.ippure.com'
  TEST_LOCATION_PRIMARY=0
  TEST_LOCATION_FALLBACK=1
  TEST_TLS_ALLOW_HOSTS='www.syu.ac.kr'
  ;;
fallback-invalid-response)
  TEST_PRIMARY_EXIT=8
  TEST_LOCATION_FALLBACK=1
  TEST_TLS_ALLOW_HOSTS='www.kit.edu'
  ;;
fallback-both-fail)
  TEST_PRIMARY_EXIT=8
  TEST_FALLBACK_EXIT=8
  TEST_LOCATION_FALLBACK=1
  TEST_TLS_ALLOW_HOSTS='www.kit.edu'
  ;;
screen-fastest)
  TEST_TLS_ALLOW_HOSTS='www.fau.de www.hu-berlin.de www.uni-goettingen.de'
  TEST_TLS_SLOW_HOSTS='www.fau.de www.hu-berlin.de'
  ;;
local-priority)
  TEST_TLS_ALLOW_HOSTS='www.fau.de www.kit.edu'
  TEST_TLS_SLOW_HOSTS='www.fau.de'
  ;;
global-fallback)
  TEST_TLS_ALLOW_HOSTS='www.kit.edu'
  ;;
screen-all-fail-first | screen-all-fail-last)
  TEST_TLS_ALLOW_HOSTS=
  ;;
screen-tls12)
  TEST_TLS12_HOSTS='www.fau.de'
  TEST_TLS_ALLOW_HOSTS='www.hu-berlin.de'
  ;;
screen-no-alpn)
  TEST_TLS_NO_ALPN_HOSTS='www.fau.de'
  TEST_TLS_ALLOW_HOSTS='www.hu-berlin.de'
  ;;
screen-cf-ray)
  TEST_TLS_ALLOW_HOSTS='www.fau.de www.hu-berlin.de'
  TEST_TLS_SLOW_HOSTS='www.hu-berlin.de'
  TEST_EDGE_HEADER_HOSTS='www.fau.de'
  TEST_EDGE_HEADER_LINES='cf-ray: fake-ray-id'
  ;;
screen-cf-server)
  TEST_TLS_ALLOW_HOSTS='www.fau.de www.hu-berlin.de'
  TEST_TLS_SLOW_HOSTS='www.hu-berlin.de'
  TEST_EDGE_HEADER_HOSTS='www.fau.de'
  TEST_EDGE_HEADER_LINES='sErVeR: CLoUdFlArE'
  ;;
screen-edge-*)
  TEST_TLS_ALLOW_HOSTS='www.fau.de www.hu-berlin.de'
  TEST_TLS_SLOW_HOSTS='www.hu-berlin.de'
  TEST_EDGE_HEADER_HOSTS='www.fau.de'
  case $TEST_SCENARIO in
  screen-edge-cloudflare) TEST_EDGE_HEADER_LINES='cf-ray: fake-ray-id' ;;
  screen-edge-cloudfront) TEST_EDGE_HEADER_LINES='x-amz-cf-id: fake-id' ;;
  screen-edge-aws) TEST_EDGE_HEADER_LINES='x-amz-request-id: fake-id' ;;
  screen-edge-fastly) TEST_EDGE_HEADER_LINES='x-fastly-request-id: fake-id' ;;
  screen-edge-akamai) TEST_EDGE_HEADER_LINES='server: akamaighost' ;;
  screen-edge-azure) TEST_EDGE_HEADER_LINES='x-azure-ref: fake-id' ;;
  screen-edge-google) TEST_EDGE_HEADER_LINES='via: 1.1 google' ;;
  screen-edge-sucuri) TEST_EDGE_HEADER_LINES='x-sucuri-id: fake-id' ;;
  screen-edge-imperva) TEST_EDGE_HEADER_LINES='x-iinfo: fake-id' ;;
  screen-edge-netlify) TEST_EDGE_HEADER_LINES='x-nf-request-id: fake-id' ;;
  screen-edge-vercel) TEST_EDGE_HEADER_LINES='x-vercel-id: fake-id' ;;
  screen-edge-bunny) TEST_EDGE_HEADER_LINES='server: bunnycdn' ;;
  esac
  ;;
screen-origin-*)
  TEST_TLS_ALLOW_HOSTS='www.fau.de www.hu-berlin.de'
  TEST_TLS_SLOW_HOSTS='www.hu-berlin.de'
  TEST_EDGE_HEADER_HOSTS='www.fau.de'
  case $TEST_SCENARIO in
  screen-origin-varnish) TEST_EDGE_HEADER_LINES='Server: Varnish\nVia: 1.1 varnish\nX-Cache: HIT' ;;
  screen-origin-apache) TEST_EDGE_HEADER_LINES='Server: Apache/2.4.58' ;;
  screen-origin-litespeed) TEST_EDGE_HEADER_LINES='Server: LiteSpeed' ;;
  screen-origin-cache-miss) TEST_EDGE_HEADER_LINES='Via: 1.1 varnish\nX-Cache: MISS' ;;
  esac
  ;;
screen-head-fail)
  TEST_TLS_ALLOW_HOSTS='www.fau.de www.hu-berlin.de'
  TEST_TLS_SLOW_HOSTS='www.hu-berlin.de'
  TEST_HEAD_FAIL_HOSTS='www.fau.de'
  ;;
screen-concurrency)
  TEST_TLS_ALLOW_HOSTS='historysanjose.org www.vta.org www.chabotcollege.edu www.gavilan.edu www.mpc.edu www.ufl.edu www.unr.edu www.washington.edu www.virginia.edu www.nd.edu'
  TEST_TLS_DELAY_MS=60
  ;;
screen-shuf-broken)
  TEST_SHUF_BROKEN=1
  ;;
offline-all)
  TEST_PRIMARY_EXIT=8
  TEST_FALLBACK_EXIT=8
  TEST_LOCATION_FALLBACK=1
  ;;
create-manual | change-manual | change-other | non-reality | read-only)
  TEST_LOCATION_PRIMARY=0
  TEST_PROBES=0
  ;;
create-rh2)
  TEST_TLS_ALLOW_HOSTS='trinitycollege.edu.sg'
  ;;
create-rh2-us)
  TEST_TLS_ALLOW_HOSTS='historysanjose.org'
  ;;
gen)
  TEST_TLS_ALLOW_HOSTS='www.hko.gov.hk'
  ;;
gen-us-san-jose)
  TEST_TLS_ALLOW_HOSTS='historysanjose.org'
  ;;
change-auto)
  TEST_TLS_ALLOW_HOSTS='www.fau.de'
  ;;
change-auto-us-los-angeles)
  TEST_TLS_ALLOW_HOSTS='lamag.org'
  ;;
*)
  fail "unknown scenario $TEST_SCENARIO"
  ;;
esac

source "$CORE_FILE"

is_sh_dir=$TEST_SH_DIR
is_core_dir="$case_dir/core"
is_conf_dir="$case_dir/conf"
is_config_json="$case_dir/config.json"
is_core_bin="$FAKE_CORE"
is_core_ver=1.14.0
is_dont_show_info=1
is_no_manage_msg=1
is_dont_get_ip=1
export ip=203.0.113.10
mkdir -p "$is_core_dir" "$is_conf_dir/.quan-meta"
cat >"$is_config_json" <<'EOF'
{"dns":{},"route":{"default_domain_resolver":"local"},"outbounds":[{"tag":"direct","type":"direct"}]}
EOF
is_port_used() { return 1; }
manage() { :; }

count_lines() {
  local count
  count=$(grep -Fc "$1" "$2" || true)
  printf '%s\n' "${count:-0}"
}

assert_created_sni() {
  local file=$1 expected=$2 got
  got=$(jq -r '.inbounds[0].tls.server_name' "$file")
  [[ $got == "$expected" ]] || fail "expected server_name $expected, got ${got:-<empty>}"
  [[ $(jq -r '.inbounds[0].tls.reality.handshake.server' "$file") == "$expected" ]] || fail "handshake SNI differs from server_name"
  [[ $(jq -r '.inbounds[0].tls.reality.handshake.server_port' "$file") == 443 ]] || fail "handshake port changed"
}

assert_proxy_clean() {
  local clear='http_proxy= https_proxy= HTTP_PROXY= HTTPS_PROXY= ALL_PROXY= all_proxy='
  if grep -Fvxq "$clear" "$FAKE_WGET_ENV_LOG"; then
    fail "wget inherited a proxy environment"
  fi
  if grep -Fvxq "$clear" "$FAKE_OPENSSL_ENV_LOG"; then
    fail "openssl inherited a proxy environment"
  fi
  [[ $http_proxy == http://script-proxy.invalid && $https_proxy == http://script-proxy.invalid && $HTTP_PROXY == http://script-proxy.invalid && $HTTPS_PROXY == http://script-proxy.invalid && $ALL_PROXY == http://script-proxy.invalid && $all_proxy == http://script-proxy.invalid ]] || fail "selection changed the script proxy environment"
}

assert_network_contract() {
  local primary=$1 fallback=$2 probes=$3 line
  [[ $(count_lines 'my.ippure.com/v1/info' "$FAKE_WGET_LOG") == "$primary" ]] || fail "expected $primary primary location requests"
  [[ $(count_lines 'ipinfo.io/country' "$FAKE_WGET_LOG") == "$fallback" ]] || fail "expected $fallback fallback location requests"
  assert_proxy_clean
  while IFS= read -r line; do
    case $line in
    *my.ippure.com/v1/info* | *ipinfo.io/country*)
      [[ $line == *'-T 10'* && $line == *'-t 1'* ]] || fail "location request missing timeout or retry limit: $line"
      ;;
    *--spider*)
      [[ $line == *'-T 8'* && $line == *'-t 1'* && $line == *'--max-redirect=0'* ]] || fail "HEAD probe missing timeout/redirect guard: $line"
      ;;
    *)
      fail "unexpected wget invocation: $line"
      ;;
    esac
  done <"$FAKE_WGET_LOG"
  if [[ $probes == 1 ]]; then
    [[ -s $FAKE_OPENSSL_LOG ]] || fail "expected TLS probes"
    if grep -Fvq -- '-alpn h2' "$FAKE_OPENSSL_LOG"; then
      fail "TLS probe missing ALPN h2"
    fi
    if grep -Fvq -- '-tls1_3' "$FAKE_OPENSSL_LOG"; then
      fail "TLS probe missing TLS 1.3 restriction"
    fi
    grep -Fxq '8' "$TIMEOUT_LOG" || fail "TLS/HEAD probes did not use an 8-second timeout"
  else
    [[ ! -s $FAKE_OPENSSL_LOG ]] || fail "unexpected TLS probes"
  fi
  if [[ $primary == 1 || $fallback == 1 ]]; then
    grep -Fxq '10' "$TIMEOUT_LOG" || fail "location lookup did not use a 10-second timeout"
  fi
}

assert_no_network() {
  [[ ! -s $FAKE_WGET_LOG ]] || fail "unexpected wget requests: $(tr '\n' ';' <"$FAKE_WGET_LOG")"
  [[ ! -s $FAKE_OPENSSL_LOG ]] || fail "unexpected openssl requests"
  [[ ! -s $TIMEOUT_LOG ]] || fail "unexpected timeout invocations"
  [[ ! -s $FAKE_WGET_ENV_LOG ]] || fail "unexpected wget environment log entries"
}

do_auto_add() {
  local protocol=${1:-reality} file
  main add "$protocol" 12345 11111111-1111-1111-1111-111111111111 || fail "automatic REALITY add failed"
  if [[ $protocol == rh2 ]]; then
    file="$is_conf_dir/VLESS-HTTP2-REALITY-12345.json"
  else
    file="$is_conf_dir/VLESS-REALITY-12345.json"
  fi
  [[ -f $file ]] || fail "automatic REALITY add did not write a configuration"
  assert_created_sni "$file" "$TEST_EXPECTED"
  [[ $(jq -r '.inbounds[0].listen' "$file") == '::' ]] || fail "default listener changed"
  [[ $is_url == *"sni=$TEST_EXPECTED"* ]] || fail "share URL did not use the selected SNI"
  if [[ $protocol == rh2 ]]; then
    [[ $(jq -r '.inbounds[0].transport.type' "$file") == http ]] || fail "HTTP2-REALITY transport changed"
  fi
  assert_network_contract "$TEST_LOCATION_PRIMARY" "$TEST_LOCATION_FALLBACK" "$TEST_PROBES"
}

write_existing_reality() {
  cat >"$is_conf_dir/VLESS-REALITY-12345.json" <<'EOF'
{"inbounds":[{"tag":"VLESS-REALITY-12345.json","type":"vless","listen":"::","listen_port":12345,"users":[{"uuid":"11111111-1111-1111-1111-111111111111","flow":"xtls-rprx-vision"}],"tls":{"enabled":true,"server_name":"old.example.com","reality":{"enabled":true,"handshake":{"server":"old.example.com","server_port":443},"private_key":"private-key-value","short_id":[""]}}}],"outbounds":[{"type":"direct"},{"tag":"public_key_public-key-value"}]}
EOF
  jq -n '{node_name:"KeptName",entry_addr:"edge.example.com",outbound_mode:"V4优先",custom:"preserve"}' >"$is_conf_dir/.quan-meta/VLESS-REALITY-12345.json.meta.json"
  cat >"$is_conf_dir/VLESS-REALITY-23456.json" <<'EOF'
{"inbounds":[{"tag":"VLESS-REALITY-23456.json","type":"vless","listen":"::","listen_port":23456,"users":[{"uuid":"22222222-2222-2222-2222-222222222222","flow":"xtls-rprx-vision"}],"tls":{"enabled":true,"server_name":"other.example.com","reality":{"enabled":true,"handshake":{"server":"other.example.com","server_port":443},"private_key":"other-private-key","short_id":[""]}}}],"outbounds":[{"type":"direct"}]}
EOF
  jq -n '{node_name:"OtherNode",custom:"keep"}' >"$is_conf_dir/.quan-meta/VLESS-REALITY-23456.json.meta.json"
}

case $TEST_SCENARIO in
create-rh2 | create-rh2-us)
  do_auto_add rh2
  ;;
create-manual)
  main add reality 12345 11111111-1111-1111-1111-111111111111 www.cloudflare.com || fail "explicit SNI add failed"
  assert_created_sni "$is_conf_dir/VLESS-REALITY-12345.json" www.cloudflare.com
  [[ $is_url == *"sni=www.cloudflare.com"* ]] || fail "explicit SNI missing from share URL"
  assert_no_network
  ;;
create-*)
  do_auto_add reality
  ;;
gen | gen-us-san-jose)
  main gen reality 12345 11111111-1111-1111-1111-111111111111 >"$case_dir/gen.out" || fail "gen failed"
  [[ ! -e "$is_conf_dir/VLESS-REALITY-12345.json" ]] || fail "gen wrote a configuration file"
  generated=$(awk 'BEGIN{printing=0} /^\{/ {printing=1} printing {print}' "$case_dir/gen.out")
  [[ $(jq -r '.inbounds[0].tls.server_name' <<<"$generated") == "$TEST_EXPECTED" ]] || fail "gen did not use the selected SNI"
  [[ $(jq -r '.inbounds[0].tls.reality.handshake.server' <<<"$generated") == "$TEST_EXPECTED" ]] || fail "gen handshake SNI differs"
  assert_network_contract "$TEST_LOCATION_PRIMARY" "$TEST_LOCATION_FALLBACK" "$TEST_PROBES"
  ;;
change-auto | change-auto-us-los-angeles)
  write_existing_reality
  cp "$is_conf_dir/VLESS-REALITY-23456.json" "$case_dir/other-node.before"
  cp "$is_conf_dir/.quan-meta/VLESS-REALITY-23456.json.meta.json" "$case_dir/other-node-meta.before"
  main change VLESS-REALITY-12345.json sni auto >/dev/null || fail "sni auto failed"
  assert_created_sni "$is_conf_dir/VLESS-REALITY-12345.json" "$TEST_EXPECTED"
  jq -e '.node_name == "KeptName" and .entry_addr == "edge.example.com" and .outbound_mode == "V4优先" and .custom == "preserve"' "$is_conf_dir/.quan-meta/VLESS-REALITY-12345.json.meta.json" >/dev/null || fail "SNI auto changed node metadata"
  jq -e '.inbounds[0].users[0].uuid == "11111111-1111-1111-1111-111111111111" and .inbounds[0].tls.reality.private_key == "private-key-value"' "$is_conf_dir/VLESS-REALITY-12345.json" >/dev/null || fail "SNI auto changed the UUID or private key"
  [[ $is_url == *"sni=$TEST_EXPECTED"* ]] || fail "share URL did not use the automatically selected SNI"
  cmp -s "$case_dir/other-node.before" "$is_conf_dir/VLESS-REALITY-23456.json" || fail "SNI auto changed another node"
  cmp -s "$case_dir/other-node-meta.before" "$is_conf_dir/.quan-meta/VLESS-REALITY-23456.json.meta.json" || fail "SNI auto changed another node's metadata"
  assert_network_contract "$TEST_LOCATION_PRIMARY" "$TEST_LOCATION_FALLBACK" "$TEST_PROBES"
  ;;
change-manual)
  write_existing_reality
  main change VLESS-REALITY-12345.json sni manual.example.com >/dev/null || fail "explicit SNI change failed"
  assert_created_sni "$is_conf_dir/VLESS-REALITY-12345.json" manual.example.com
  assert_no_network
  ;;
change-other)
  write_existing_reality
  main change VLESS-REALITY-12345.json name ChangedName >/dev/null || fail "name change failed"
  assert_created_sni "$is_conf_dir/VLESS-REALITY-12345.json" old.example.com
  assert_no_network
  ;;
non-reality)
  main add ss 12345 test-password aes-128-gcm >/dev/null || fail "non-REALITY add failed"
  [[ -f "$is_conf_dir/Shadowsocks-12345.json" ]] || fail "non-REALITY configuration was not created"
  assert_no_network
  ;;
read-only)
  write_existing_reality
  main info VLESS-REALITY-12345.json >/dev/null || fail "info failed"
  [[ $is_url == *"sni=old.example.com"* ]] || fail "read-only info changed the existing SNI"
  main help >/dev/null || fail "help failed"
  assert_no_network
  ;;
screen-concurrency)
  main add reality 12345 11111111-1111-1111-1111-111111111111 || fail "concurrency add failed"
  selected=$(jq -r '.inbounds[0].tls.server_name' "$is_conf_dir/VLESS-REALITY-12345.json")
  [[ " $TEST_TLS_ALLOW_HOSTS " == *" $selected "* ]] || fail "selected SNI $selected is outside the qualified pool"
  max_concurrency=$(awk '$2 == "start" { active++; if (active > max) max = active } $2 == "end" { active-- } END { print max + 0 }' "$FAKE_OPENSSL_TIMING_LOG")
  ((max_concurrency >= 2)) || fail "TLS probes did not run concurrently (max=$max_concurrency)"
  ((max_concurrency <= 4)) || fail "TLS probe concurrency exceeded the 4-job limit (max=$max_concurrency)"
  assert_network_contract "$TEST_LOCATION_PRIMARY" "$TEST_LOCATION_FALLBACK" "$TEST_PROBES"
  ;;
offline-all)
  do_auto_add reality
  ;;
fallback-* | screen-* | local-priority | global-fallback)
  do_auto_add reality
  ;;
*)
  fail "unknown scenario $TEST_SCENARIO"
  ;;
esac
CASE
}

expect_case() {
  local core=$1 scenario=$2 primary=$3 fallback=$4 expected=$5 choice=${6:-first}
  run_case "$core" "$scenario" "$primary" "$fallback" "$expected" "$choice"
  echo "PASS: ${core##*/} $scenario"
}

for core_file in "$repo_root/src/core.sh"; do
  expect_case "$core_file" create-us-san-jose '{"countryCode":"US","city":"San Jose"}' '' historysanjose.org
  expect_case "$core_file" create-us-los-angeles '{"countryCode":"US","city":"Los Angeles"}' '' lamag.org
  expect_case "$core_file" create-us-other-city '{"countryCode":"US","city":"San Diego"}' '' www.ufl.edu
  expect_case "$core_file" create-us-no-city '{"countryCode":"US"}' '' www.unr.edu
  expect_case "$core_file" create-us-empty-city '{"countryCode":"US","city":""}' '' www.virginia.edu
  expect_case "$core_file" create-us-california '{"countryCode":"US","city":"California","regionCode":"CA"}' '' www.nd.edu
  expect_case "$core_file" create-non-us-san-jose '{"countryCode":"IT","city":"San Jose"}' '' www.kit.edu
  expect_case "$core_file" create-us-bad-city '{"countryCode":"US","city":7}' '' www.washington.edu
  expect_case "$core_file" create-ca '{"countryCode":"CA"}' '' www.uwo.ca
  expect_case "$core_file" create-jp '{"countryCode":"JP"}' '' www.titech.ac.jp
  expect_case "$core_file" create-hk '{"countryCode":"HK"}' '' www.hko.gov.hk
  expect_case "$core_file" create-sg '{"countryCode":"SG"}' '' trinitycollege.edu.sg
  expect_case "$core_file" create-tw '{"countryCode":"TW"}' '' www.pccu.edu.tw
  expect_case "$core_file" create-kr '{"countryCode":"KR"}' '' www.syu.ac.kr
  expect_case "$core_file" create-gb '{"countryCode":"GB"}' '' www.strath.ac.uk
  expect_case "$core_file" create-de '{"countryCode":"DE"}' '' www.polimi.it
  expect_case "$core_file" create-nl '{"countryCode":"NL"}' '' www.rijksoverheid.nl
  expect_case "$core_file" create-eu '{"countryCode":"IT"}' '' www.polimi.it
  expect_case "$core_file" create-unknown '{"countryCode":"BR"}' '' www.kit.edu
  expect_case "$core_file" fallback-primary '' 'SG' trinitycollege.edu.sg
  expect_case "$core_file" fallback-invalid-json '{"countryCode":' 'JP' www.titech.ac.jp
  expect_case "$core_file" fallback-missing-country '{"city":"Frankfurt"}' 'CA' www.uwo.ca
  expect_case "$core_file" fallback-bad-type '{"countryCode":7}' 'JP' www.titech.ac.jp
  expect_case "$core_file" fallback-array '[{"countryCode":"DE"}]' 'CA' www.uwo.ca
  expect_case "$core_file" fallback-timeout '' 'KR' www.syu.ac.kr
  expect_case "$core_file" fallback-invalid-response '' 'not-a-country' www.kit.edu
  expect_case "$core_file" fallback-both-fail '' '' www.kit.edu
  expect_case "$core_file" screen-fastest '{"countryCode":"DE"}' '' www.uni-goettingen.de
  expect_case "$core_file" local-priority '{"countryCode":"DE"}' '' www.fau.de
  expect_case "$core_file" global-fallback '{"countryCode":"CA"}' '' www.kit.edu
  expect_case "$core_file" screen-all-fail-first '{"countryCode":"DE"}' '' www.fau.de first
  expect_case "$core_file" screen-all-fail-last '{"countryCode":"DE"}' '' www.curtin.edu.au last
  expect_case "$core_file" screen-shuf-broken '{"countryCode":"DE"}' '' www.fau.de first
  expect_case "$core_file" screen-tls12 '{"countryCode":"DE"}' '' www.hu-berlin.de
  expect_case "$core_file" screen-no-alpn '{"countryCode":"DE"}' '' www.hu-berlin.de
  expect_case "$core_file" screen-cf-ray '{"countryCode":"DE"}' '' www.hu-berlin.de
  expect_case "$core_file" screen-cf-server '{"countryCode":"DE"}' '' www.hu-berlin.de
  expect_case "$core_file" screen-edge-cloudflare '{"countryCode":"DE"}' '' www.hu-berlin.de
  expect_case "$core_file" screen-edge-cloudfront '{"countryCode":"DE"}' '' www.hu-berlin.de
  expect_case "$core_file" screen-edge-aws '{"countryCode":"DE"}' '' www.hu-berlin.de
  expect_case "$core_file" screen-edge-fastly '{"countryCode":"DE"}' '' www.hu-berlin.de
  expect_case "$core_file" screen-edge-akamai '{"countryCode":"DE"}' '' www.hu-berlin.de
  expect_case "$core_file" screen-edge-azure '{"countryCode":"DE"}' '' www.hu-berlin.de
  expect_case "$core_file" screen-edge-google '{"countryCode":"DE"}' '' www.hu-berlin.de
  expect_case "$core_file" screen-edge-sucuri '{"countryCode":"DE"}' '' www.hu-berlin.de
  expect_case "$core_file" screen-edge-imperva '{"countryCode":"DE"}' '' www.hu-berlin.de
  expect_case "$core_file" screen-edge-netlify '{"countryCode":"DE"}' '' www.hu-berlin.de
  expect_case "$core_file" screen-edge-vercel '{"countryCode":"DE"}' '' www.hu-berlin.de
  expect_case "$core_file" screen-edge-bunny '{"countryCode":"DE"}' '' www.hu-berlin.de
  expect_case "$core_file" screen-origin-varnish '{"countryCode":"DE"}' '' www.fau.de
  expect_case "$core_file" screen-origin-apache '{"countryCode":"DE"}' '' www.fau.de
  expect_case "$core_file" screen-origin-litespeed '{"countryCode":"DE"}' '' www.fau.de
  expect_case "$core_file" screen-origin-cache-miss '{"countryCode":"DE"}' '' www.fau.de
  expect_case "$core_file" screen-head-fail '{"countryCode":"DE"}' '' www.hu-berlin.de
  expect_case "$core_file" screen-concurrency '{"countryCode":"US","city":"San Jose"}' '' any
  expect_case "$core_file" offline-all '' '' www.kit.edu first
  expect_case "$core_file" create-manual '{"countryCode":"DE"}' '' www.cloudflare.com
  expect_case "$core_file" create-rh2 '{"countryCode":"SG"}' '' trinitycollege.edu.sg
  expect_case "$core_file" create-rh2-us '{"countryCode":"US","city":"San Jose"}' '' historysanjose.org
  expect_case "$core_file" gen '{"countryCode":"HK"}' '' www.hko.gov.hk
  expect_case "$core_file" gen-us-san-jose '{"countryCode":"US","city":"San Jose"}' '' historysanjose.org
  expect_case "$core_file" change-auto '{"countryCode":"DE"}' '' www.fau.de
  expect_case "$core_file" change-auto-us-los-angeles '{"countryCode":"US","city":"Los Angeles"}' '' lamag.org
  expect_case "$core_file" change-manual '{"countryCode":"DE"}' '' manual.example.com
  expect_case "$core_file" change-other '{"countryCode":"DE"}' '' old.example.com
  expect_case "$core_file" non-reality '{"countryCode":"DE"}' '' ''
  expect_case "$core_file" read-only '{"countryCode":"DE"}' '' old.example.com
done

# --- Static SNI candidate pool regression checks (Issue #145) ---
# shellcheck source=/dev/null
source "$repo_root/src/sni.sh"
# shellcheck source=/dev/null
source "$repo_root/src/sni-probe.sh"
# shellcheck source=/dev/null
source "$repo_root/src/sni-selection.sh"

removed_static_domains=(
  www.amazon.com www.ibm.com www.tesla.com www.amd.com
  www.noaa.gov www.stanford.edu www.rosicrucianpark.org
  www.ubc.ca www.mcgill.ca www.u-tokyo.ac.jp www.cuhk.edu.hk
  www.imperial.ac.uk www.ox.ac.uk www.ucl.ac.uk
  www.ntu.edu.sg www.nycu.edu.tw www.upf.edu www.kuleuven.be
)
static_pool_names=(
  _sni_pool_us _sni_pool_us_san_jose _sni_pool_us_los_angeles
  _sni_pool_ca _sni_pool_jp _sni_pool_hk _sni_pool_sg _sni_pool_tw
  _sni_pool_kr _sni_pool_gb _sni_pool_de _sni_pool_nl _sni_pool_eu
  _sni_pool_de_merged _sni_pool_nl_merged _sni_pool_gb_merged _sni_pool_global
)
for pool_name in "${static_pool_names[@]}"; do
  eval "pool=(\"\${${pool_name}[@]}\")"
  ((${#pool[@]} >= 15)) || fail "$pool_name has fewer than 15 candidates (${#pool[@]})"
  mapfile -t deduped < <(sni_dedup_pool "${pool[@]}")
  ((${#deduped[@]} == ${#pool[@]})) || fail "$pool_name contains duplicate candidates"
  for removed in "${removed_static_domains[@]}"; do
    [[ " ${pool[*]} " != *" $removed "* ]] || fail "$pool_name still contains removed domain $removed"
  done
done
((${#_sni_pool_global[@]} >= 15)) || fail 'global pool has fewer than 15 candidates'
((${#_sni_pool_us[@]} >= 20)) || fail 'US pool has fewer than 20 candidates'
((${#_sni_pool_de[@]} >= 20)) || fail 'DE pool has fewer than 20 candidates'
((${#_sni_pool_nl[@]} >= 20)) || fail 'NL pool has fewer than 20 candidates'
((${#_sni_pool_gb[@]} >= 20)) || fail 'GB pool has fewer than 20 candidates'
[[ ${_sni_pool_global[0]} == www.kit.edu ]] || fail "unexpected global default domain: ${_sni_pool_global[0]}"
[[ $(sni_region_for_country NL '') == nl ]] || fail 'NL did not map to nl region'
[[ $(sni_region_for_country FR '') == eu ]] || fail 'FR did not map to eu region'

mapfile -t all_unique_domains < <(sni_dedup_pool \
  "${_sni_pool_us[@]}" "${_sni_pool_us_san_jose[@]}" "${_sni_pool_us_los_angeles[@]}" \
  "${_sni_pool_ca[@]}" "${_sni_pool_jp[@]}" "${_sni_pool_hk[@]}" "${_sni_pool_sg[@]}" \
  "${_sni_pool_tw[@]}" "${_sni_pool_kr[@]}" "${_sni_pool_gb[@]}" "${_sni_pool_de[@]}" \
  "${_sni_pool_nl[@]}" "${_sni_pool_eu[@]}" "${_sni_pool_global[@]}")
((${#all_unique_domains[@]} == 235)) || fail "expected 235 unique domains across all pools, got ${#all_unique_domains[@]}"

for region in us us-san-jose us-los-angeles ca jp hk sg tw kr gb de nl eu global; do
  mapfile -t region_pool < <(sni_pool_for_region "$region")
  ((${#region_pool[@]} >= 15)) || fail "$region pool has fewer than 15 candidates"
  mapfile -t static_pool < <(sni_static_pool "$region")
  ((${#static_pool[@]} >= ${#region_pool[@]})) || fail "$region static pool lost local candidates"
  for index in "${!region_pool[@]}"; do
    [[ ${static_pool[index]} == "${region_pool[index]}" ]] || fail "$region static pool does not preserve local pool order"
  done
  mapfile -t deduped < <(sni_dedup_pool "${static_pool[@]}")
  ((${#deduped[@]} == ${#static_pool[@]})) || fail "$region static pool contains duplicates"
done

# --- Sampled screening contract checks ---
# 1) When sampled batch succeeds, probe count is capped at _sni_local_sample_size (10 < 35).
sampled_log="$workdir/sampled-probes.log"
: >"$sampled_log"
sni_fast_screen_pool() {
  local h
  for h in "$@"; do
    printf '%s\n' "$h" >>"$sampled_log"
    printf '10 %s\n' "$h"
  done
}
mapfile -t sampled_out < <(_sni_screen_pool_sampled 10 "${_sni_pool_nl_merged[@]}")
((${#sampled_out[@]} == 10)) || fail "sampled screen returned ${#sampled_out[@]} results instead of 10"
(($(wc -l <"$sampled_log") == 10)) || fail "sampled screen probed $(wc -l <"$sampled_log") hosts instead of 10"

# 2) When first sample returns empty, remaining unsampled hosts are screened as fallback.
fallback_log="$workdir/fallback-probes.log"
: >"$fallback_log"
sni_fast_screen_pool() {
  local h had_prev=0
  [[ -s $fallback_log ]] && had_prev=1
  for h in "$@"; do
    printf '%s\n' "$h" >>"$fallback_log"
  done
  if ((had_prev)); then
    printf '25 %s\n' "$1"
  fi
}
mapfile -t fallback_out < <(_sni_screen_pool_sampled 10 "${_sni_pool_nl_merged[@]}")
((${#fallback_out[@]} == 1)) || fail "sampled fallback did not recover on second batch"
(($(wc -l <"$fallback_log") == ${#_sni_pool_nl_merged[@]})) || fail "sampled fallback did not cover all ${#_sni_pool_nl_merged[@]} hosts"

echo 'All REALITY SNI tests passed.'
