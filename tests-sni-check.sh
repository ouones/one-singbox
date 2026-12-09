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
post=0
postdata=
while (($#)); do
  case $1 in
    --post-data=*)
      post=1
      postdata=${1#--post-data=}
      shift
      ;;
    http*)
      url=$1
      shift
      ;;
    *) shift ;;
  esac
done
case $url in
*api.globalping.io/v1/measurements)
  if [[ $post == 1 ]]; then
    printf '%s\n' "$postdata" >"$FAKE_GLOBALPING_BODY_LOG"
    case ${TEST_GLOBALPING_MODE:-ok} in
      postfail) exit 4 ;;
      ratelimit) printf '{"message":"rate limit"}'; exit 8 ;;
      empty) printf ''; exit 0 ;;
      noid) printf '{"probesCount":1}'; exit 0 ;;
      badid) printf '{"id":"bad/id","probesCount":1}'; exit 0 ;;
      *) printf '{"id":"m1","probesCount":1}'; exit 0 ;;
    esac
  fi
  exit 4
  ;;
*api.globalping.io/v1/measurements/*)
  case ${TEST_GLOBALPING_MODE:-ok} in
    pollfail) exit 8 ;;
    stuck) printf '{"status":"in-progress"}\n' ;;
    noresults) printf '{"status":"finished","results":[]}\n' ;;
    unreachable) printf '{"status":"finished","results":[{"result":{"status":"failed"}}]}\n' ;;
    noip) printf '{"status":"finished","results":[{"result":{"status":"finished","statusCode":200}}]}\n' ;;
    *) printf '{"status":"finished","results":[{"result":{"status":"finished","statusCode":200,"resolvedAddress":"203.0.113.5"}}]}\n' ;;
  esac
  exit 0
  ;;
*ipinfo.io/*)
  case ${TEST_IP_LOOKUP_MODE:-ok} in
    fail) exit 8 ;;
    empty) printf ''; exit 0 ;;
    *) printf '%s\n' "${TEST_IP_COUNTRY:-US}"; exit 0 ;;
  esac
  ;;
*)
  host=${url#https://}
  host=${host%%/*}
  case ${TEST_HEAD_MODE:-ok} in
    fail) exit 4 ;;
    ok) printf '  HTTP/1.1 200 OK\r\n  Server: nginx\r\n' >&2 ;;
    *)
      printf '  HTTP/1.1 200 OK\r\n' >&2
      printf '  %b\r\n' "${TEST_HEAD_LINES:-}" >&2
      ;;
  esac
  exit 0
  ;;
esac
FAKE_WGET

cat >"$fake_bin/timeout" <<'FAKE_TIMEOUT'
#!/usr/bin/env bash
seconds=$1
shift
printf '%s\n' "$seconds" >>"$TIMEOUT_LOG"
printf '%s\n' "$*" >>"$TIMEOUT_ARGS_LOG"
if [[ ${TEST_TIMEOUT_URL:-} && " $* " == *"$TEST_TIMEOUT_URL"* ]]; then
  exit 124
fi
exec /usr/bin/timeout "$seconds" "$@"
FAKE_TIMEOUT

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
delay_ms=${TEST_TLS_DELAY_MS:-5}
if [[ " ${TEST_TLS_FAST_HOSTS:-} " == *" $host "* ]]; then
  delay_ms=${TEST_TLS_FAST_DELAY_MS:-1}
fi
printf -v delay '0.%03d' "$delay_ms"
/usr/bin/sleep "$delay"
case ${TEST_TLS_MODE:-ok} in
  fail)
    printf 'connect: Connection refused\n' >&2
    exit 1
    ;;
  tls12)
    printf 'Protocol  : TLSv1.2\nALPN protocol: h2\n'
    ;;
  no-alpn)
    printf 'Protocol  : TLSv1.3\n'
    ;;
  ok-nul)
    printf 'Protocol  : TLSv1.3\nALPN protocol: h2\n\0\0\004\0\0\0\0\0\0\n'
    ;;
  tls13-summary-new)
    # OpenSSL 3.0.x with </dev/null: no SSL-Session block, only the handshake summary.
    printf 'New, TLSv1.3, Cipher is TLS_AES_256_GCM_SHA384\nALPN protocol: h2\n'
    ;;
  tls13-summary-reused)
    printf 'Reused, TLSv1.3, Cipher is TLS_AES_128_GCM_SHA256\nALPN protocol: h2\n'
    ;;
  tls12-summary)
    printf 'New, TLSv1.2, Cipher is ECDHE-RSA-AES128-GCM-SHA256\nALPN protocol: h2\n'
    ;;
  tls13-summary-no-alpn)
    printf 'New, TLSv1.3, Cipher is TLS_AES_256_GCM_SHA384\n'
    ;;
  tls13-summary-none)
    printf 'New, (NONE), Cipher is (NONE)\nALPN protocol: h2\n'
    ;;
  tls13-summary-midline)
    # A summary fragment in the middle of a line must not count as TLSv1.3.
    printf 'Protocol  : TLSv1.2\nnote New, TLSv1.3, Cipher is TLS_AES_256_GCM_SHA384\nALPN protocol: h2\n'
    ;;
  fail-with-tls13)
    printf 'Protocol  : TLSv1.3\nALPN protocol: h2\n'
    exit 1
    ;;
  *)
    printf 'Protocol  : TLSv1.3\nALPN protocol: h2\n'
    ;;
esac
printf '%s\n' "probed $host" >>"$FAKE_OPENSSL_HOST_LOG"
FAKE_OPENSSL

for tool in sing-box service python3; do
  cat >"$fake_bin/$tool" <<FAKE_TOOL
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"\$FAKE_SYSTEM_LOG"
exit 0
FAKE_TOOL
done

cat >"$fake_bin/systemctl" <<'FAKE_SYSTEMCTL'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_SYSTEM_LOG"
case $1 in
  show) printf '4321\n' ;;
esac
exit 0
FAKE_SYSTEMCTL

cat >"$fake_bin/sleep" <<'FAKE_SLEEP'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_SLEEP_LOG"
exit 0
FAKE_SLEEP

chmod +x "$fake_bin"/*

cat >"$workdir/sni-tty-case.sh" <<'TTY_CASE'
#!/usr/bin/env bash
set -o pipefail

case_dir=${TEST_LOG_DIR:?}
export FAKE_WGET_LOG="$case_dir/wget.log"
export FAKE_WGET_ENV_LOG="$case_dir/wget-env.log"
export FAKE_GLOBALPING_BODY_LOG="$case_dir/globalping-body.log"
export FAKE_OPENSSL_LOG="$case_dir/openssl.log"
export FAKE_OPENSSL_ENV_LOG="$case_dir/openssl-env.log"
export FAKE_OPENSSL_HOST_LOG="$case_dir/openssl-host.log"
export TIMEOUT_LOG="$case_dir/timeout.log"
export TIMEOUT_ARGS_LOG="$case_dir/timeout-args.log"
export FAKE_SLEEP_LOG="$case_dir/sleep.log"
export FAKE_SYSTEM_LOG="$case_dir/system.log"
: >"$FAKE_WGET_LOG"
: >"$FAKE_WGET_ENV_LOG"
: >"$FAKE_GLOBALPING_BODY_LOG"
: >"$FAKE_OPENSSL_LOG"
: >"$FAKE_OPENSSL_ENV_LOG"
: >"$FAKE_OPENSSL_HOST_LOG"
: >"$TIMEOUT_LOG"
: >"$TIMEOUT_ARGS_LOG"
: >"$FAKE_SLEEP_LOG"
: >"$FAKE_SYSTEM_LOG"

export http_proxy=http://script-proxy.invalid
export https_proxy=http://script-proxy.invalid
export HTTP_PROXY=http://script-proxy.invalid
export HTTPS_PROXY=http://script-proxy.invalid
export ALL_PROXY=http://script-proxy.invalid
export all_proxy=http://script-proxy.invalid

source "$CORE_FILE"

is_sh_dir=$TEST_SH_DIR
is_core_dir="$case_dir/core"
is_conf_dir="$case_dir/conf"
is_config_json="$case_dir/config.json"
is_core_bin="$TEST_BIN/sing-box"
is_core_ver=1.14.0
is_dont_show_info=1
is_no_manage_msg=1
is_dont_get_ip=1
export ip=203.0.113.10
mkdir -p "$is_core_dir" "$is_conf_dir/.quan-meta"
cat >"$is_config_json" <<'EOF'
{"dns":{},"route":{"default_domain_resolver":"local"},"outbounds":[{"tag":"direct","type":"direct"}]}
EOF
cat >"$is_conf_dir/VLESS-REALITY-12345.json" <<'EOF'
{"inbounds":[{"tag":"VLESS-REALITY-12345.json","type":"vless","listen":"::","listen_port":12345,"users":[{"uuid":"11111111-1111-1111-1111-111111111111","flow":"xtls-rprx-vision"}],"tls":{"enabled":true,"server_name":"old.example.com","reality":{"enabled":true,"handshake":{"server":"old.example.com","server_port":443},"private_key":"private-key-value","short_id":[""]}}}],"outbounds":[{"type":"direct"}]}
EOF
jq -n '{node_name:"KeptName",custom:"preserve"}' >"$is_conf_dir/.quan-meta/VLESS-REALITY-12345.json.meta.json"
is_port_used() { return 1; }
manage() { :; }

cp -a "$is_conf_dir" "$case_dir/conf.before"
cp "$is_config_json" "$case_dir/config.before"

set +e
case $TEST_SCENARIO in
menu-*)
    system_tools_menu
    ;;
*)
    main sni-check
    ;;
esac
rc=$?
set -e

diff -r "$case_dir/conf.before" "$is_conf_dir" >/dev/null || { echo 'read-only check failed: configuration directory changed' >&2; exit 90; }
cmp -s "$case_dir/config.before" "$is_config_json" || { echo 'read-only check failed: config.json changed' >&2; exit 90; }
[[ ! -s $FAKE_SYSTEM_LOG ]] || { echo 'read-only check failed: service or sing-box command invoked' >&2; exit 91; }
exit "$rc"
TTY_CASE


fail() {
  echo "FAIL: $1" >&2
  exit 1
}

run_case() {
  local name=$1 domain=$2 expected_rc=$3 expected_skip=$4 expected_risk=$5
  shift 5
  echo "--- $name"
  env TEST_SCENARIO="$name" TEST_DOMAIN="$domain" TEST_EXPECTED_RC="$expected_rc" \
    TEST_EXPECT_SKIP="$expected_skip" TEST_EXPECT_RISK="$expected_risk" \
    CORE_FILE="$repo_root/src/core.sh" TEST_BIN="$fake_bin" TEST_SH_DIR="$repo_root" \
    PATH="$fake_bin:$PATH" "$@" bash <<'CASE' || fail "$name"
set -o pipefail

case_dir=$(mktemp -d)
cleanup_case() { rm -rf "$case_dir"; }
trap cleanup_case EXIT
fail() { echo "FAIL($TEST_SCENARIO): $1" >&2; printf '\n--- output ---\n%s\n' "${output:-}" >&2; exit 1; }

export FAKE_WGET_LOG="$case_dir/wget.log"
export FAKE_WGET_ENV_LOG="$case_dir/wget-env.log"
export FAKE_GLOBALPING_BODY_LOG="$case_dir/globalping-body.log"
export FAKE_OPENSSL_LOG="$case_dir/openssl.log"
export FAKE_OPENSSL_ENV_LOG="$case_dir/openssl-env.log"
export FAKE_OPENSSL_HOST_LOG="$case_dir/openssl-host.log"
export TIMEOUT_LOG="$case_dir/timeout.log"
export TIMEOUT_ARGS_LOG="$case_dir/timeout-args.log"
export FAKE_SLEEP_LOG="$case_dir/sleep.log"
export FAKE_SYSTEM_LOG="$case_dir/system.log"
: >"$FAKE_WGET_LOG"
: >"$FAKE_WGET_ENV_LOG"
: >"$FAKE_GLOBALPING_BODY_LOG"
: >"$FAKE_OPENSSL_LOG"
: >"$FAKE_OPENSSL_ENV_LOG"
: >"$FAKE_OPENSSL_HOST_LOG"
: >"$TIMEOUT_LOG"
: >"$TIMEOUT_ARGS_LOG"
: >"$FAKE_SLEEP_LOG"
: >"$FAKE_SYSTEM_LOG"

export http_proxy=http://script-proxy.invalid
export https_proxy=http://script-proxy.invalid
export HTTP_PROXY=http://script-proxy.invalid
export HTTPS_PROXY=http://script-proxy.invalid
export ALL_PROXY=http://script-proxy.invalid
export all_proxy=http://script-proxy.invalid

source "$CORE_FILE"

is_sh_dir=$TEST_SH_DIR
is_core_dir="$case_dir/core"
is_conf_dir="$case_dir/conf"
is_config_json="$case_dir/config.json"
is_core_bin="$TEST_BIN/sing-box"
is_core_ver=1.14.0
is_dont_show_info=1
is_no_manage_msg=1
is_dont_get_ip=1
export ip=203.0.113.10
mkdir -p "$is_core_dir" "$is_conf_dir/.quan-meta"
cat >"$is_config_json" <<'EOF'
{"dns":{},"route":{"default_domain_resolver":"local"},"outbounds":[{"tag":"direct","type":"direct"}]}
EOF
cat >"$is_conf_dir/VLESS-REALITY-12345.json" <<'EOF'
{"inbounds":[{"tag":"VLESS-REALITY-12345.json","type":"vless","listen":"::","listen_port":12345,"users":[{"uuid":"11111111-1111-1111-1111-111111111111","flow":"xtls-rprx-vision"}],"tls":{"enabled":true,"server_name":"old.example.com","reality":{"enabled":true,"handshake":{"server":"old.example.com","server_port":443},"private_key":"private-key-value","short_id":[""]}}}],"outbounds":[{"type":"direct"}]}
EOF
jq -n '{node_name:"KeptName",custom:"preserve"}' >"$is_conf_dir/.quan-meta/VLESS-REALITY-12345.json.meta.json"
is_port_used() { return 1; }
manage() { :; }

cp -a "$is_conf_dir" "$case_dir/conf.before"
cp "$is_config_json" "$case_dir/config.before"

count_lines() {
  local count
  count=$(grep -Fc "$1" "$2" 2>/dev/null || true)
  printf '%s\n' "${count:-0}"
}

assert_proxy_clean() {
  local clear='http_proxy= https_proxy= HTTP_PROXY= HTTPS_PROXY= ALL_PROXY= all_proxy='
  if grep -Fvxq "$clear" "$FAKE_WGET_ENV_LOG"; then
    fail "wget inherited a proxy environment"
  fi
  if grep -Fvxq "$clear" "$FAKE_OPENSSL_ENV_LOG"; then
    fail "openssl inherited a proxy environment"
  fi
  [[ $http_proxy == http://script-proxy.invalid && $https_proxy == http://script-proxy.invalid && $HTTP_PROXY == http://script-proxy.invalid && $HTTPS_PROXY == http://script-proxy.invalid && $ALL_PROXY == http://script-proxy.invalid && $all_proxy == http://script-proxy.invalid ]] || fail "check changed the script proxy environment"
}

assert_no_network() {
  [[ ! -s $FAKE_WGET_LOG ]] || fail "unexpected wget requests: $(tr '\n' ';' <"$FAKE_WGET_LOG")"
  [[ ! -s $FAKE_OPENSSL_LOG ]] || fail "unexpected openssl requests"
  [[ ! -s $TIMEOUT_LOG ]] || fail "unexpected timeout invocations"
}

assert_read_only() {
  diff -r "$case_dir/conf.before" "$is_conf_dir" >/dev/null || fail "configuration directory changed"
  cmp -s "$case_dir/config.before" "$is_config_json" || fail "config.json changed"
  [[ ! -s $FAKE_SYSTEM_LOG ]] || fail "service or sing-box command was invoked: $(tr '\n' ';' <"$FAKE_SYSTEM_LOG")"
}

if [[ $TEST_SCENARIO == auto-* ]]; then
  set +e
  output=$(main sni-check 2>&1)
  rc=$?
  set -e
  [[ $rc == "$TEST_EXPECTED_RC" ]] || fail "expected exit $TEST_EXPECTED_RC, got $rc"
  [[ $output != *'ignored null byte'* ]] || fail "unexpected bash null-byte warning in output"
  [[ $output == *'当前地区: us'* ]] || fail "missing detected region"
  [[ $output != *'用法:'* ]] || fail "no-argument call printed usage"
  [[ $output != *'请输入编号'* ]] || fail "non-TTY call prompted for input"
  if [[ $TEST_SCENARIO == auto-ok ]]; then
    [[ $output == *'SNI 测速排行'* && $output == *'当前地区本土推荐'* && $output == *'全球通用兜底池'* ]] || fail "missing grouped ranking"
    printf '%s\n' "$output" | awk '$1 ~ /^[0-9]+\)$/ { n=$1; sub(/\).*/, "", n); if (n != ++count) bad=1 } END { if (bad || count != 14) exit 1 }' || fail "ranking is not numbered 1-14 consecutively"
    auto_host=$(printf '%s\n' "$output" | awk '$1 == "1)" { print $2; exit }')
    auto_second=$(printf '%s\n' "$output" | awk '$1 == "2)" { print $2; exit }')
    [[ $auto_host && $auto_second ]] || fail "missing ranked candidates"
    [[ $output == *"自动选择延迟最低的候选: $auto_host"* ]] || fail "missing automatic #1 selection"
    [[ $output == *"SNI 四重体检: $auto_host"* ]] || fail "did not quad-check the #1 candidate"
    [[ $output == *"SNI 建议: $auto_host"* ]] || fail "missing recommendation"
    [[ $(count_lines "probed $auto_host" "$FAKE_OPENSSL_HOST_LOG") == 2 ]] || fail "expected the #1 candidate to be screened once and quad-checked once"
    [[ $(count_lines "probed $auto_second" "$FAKE_OPENSSL_HOST_LOG") == 1 ]] || fail "quad-check ran on more than the #1 candidate"
    jq -e --arg target "$auto_host" '.target == $target' "$FAKE_GLOBALPING_BODY_LOG" >/dev/null || fail "Globalping target is not the #1 candidate"
  else
    [[ $output == *'候选池测速全部未命中'* ]] || fail "missing all-candidates-failed message"
    [[ $output != *'SNI 测速排行'* ]] || fail "printed a ranking with no candidates"
    [[ $output != *'SNI 四重体检'* ]] || fail "ran a quad check with no candidates"
    [[ ! -s $FAKE_GLOBALPING_BODY_LOG ]] || fail "unexpected Globalping measurement"
  fi
  while IFS= read -r line; do
    [[ $line == *'-t 1'* ]] || fail "wget call without retry limit: $line"
    [[ $line == *'-T '* ]] || fail "wget call without timeout: $line"
  done <"$FAKE_WGET_LOG"
  assert_proxy_clean
  assert_read_only
  echo "PASS: $TEST_SCENARIO"
  exit 0
fi

if [[ $TEST_SCENARIO == sb-sni-unaffected ]]; then
  set +e
  output=$(main sni VLESS-REALITY-12345.json manual.example.com 2>&1)
  rc=$?
  set -e
  [[ $rc == 0 ]] || fail "sb sni exited $rc"
  [[ $(jq -r '.inbounds[0].tls.server_name' "$is_conf_dir/VLESS-REALITY-12345.json") == manual.example.com ]] || fail "sb sni did not update the SNI"
  [[ $(jq -r '.inbounds[0].tls.reality.handshake.server' "$is_conf_dir/VLESS-REALITY-12345.json") == manual.example.com ]] || fail "sb sni did not update the handshake server"
  assert_no_network
  echo "PASS: $TEST_SCENARIO"
  exit 0
fi

set +e
output=$(main sni-check "$TEST_DOMAIN" 2>&1)
rc=$?
set -e

[[ $rc == "$TEST_EXPECTED_RC" ]] || fail "expected exit $TEST_EXPECTED_RC, got $rc"
[[ $output != *'ignored null byte'* ]] || fail "unexpected bash null-byte warning in output"
if [[ $TEST_EXPECTED_RC == 0 ]]; then
  [[ $output == *'SNI 建议:'* ]] || fail "missing SNI suggestion"
  [[ $output != *'体检结论: 存在'* ]] || fail "unexpected risk verdict"
else
  [[ $output != *'SNI 建议:'* ]] || fail "risk verdict printed an SNI suggestion"
fi
if [[ $TEST_EXPECT_SKIP == 1 ]]; then
  [[ $output == *'国内探针暂跳过'* ]] || fail "missing graceful-degradation note"
else
  [[ $output != *'国内探针暂跳过'* ]] || fail "unexpected graceful-degradation note"
fi
if [[ -n $TEST_EXPECT_RISK ]]; then
  [[ $output == *"$TEST_EXPECT_RISK"* ]] || fail "missing risk text: $TEST_EXPECT_RISK"
fi
if [[ -n ${TEST_EXPECT_OUTPUT:-} ]]; then
  [[ $output == *"$TEST_EXPECT_OUTPUT"* ]] || fail "missing output text: $TEST_EXPECT_OUTPUT"
fi
expected_domain=${TEST_EXPECT_DOMAIN:-$TEST_DOMAIN}
if [[ ${TEST_EXPECT_NO_NETWORK:-0} != 1 && -n $expected_domain ]]; then
  [[ $output == *"SNI 四重体检: $expected_domain"* ]] || fail "missing sanitized domain header"
fi
if [[ ${TEST_ALL_FOUR_PASS:-0} == 1 ]]; then
  for line in \
    '[1/4] TLSv1.3 + HTTP/2 (ALPN h2): 通过' \
    '[2/4] 非公共 CDN / 云边缘: 通过' \
    '[3/4] 中国大陆直连可达性: 通过' \
    '[4/4] 无中国境内 CDN: 通过'; do
    [[ $output == *"$line"* ]] || fail "missing passing check: $line"
  done
fi
if [[ ${TEST_EXPECT_NO_NETWORK:-0} == 1 ]]; then
  assert_no_network
  assert_read_only
  echo "PASS: $TEST_SCENARIO"
  exit 0
fi

assert_proxy_clean
while IFS= read -r line; do
  [[ $line == *'-t 1'* ]] || fail "wget call without retry limit: $line"
  [[ $line == *'-T '* ]] || fail "wget call without timeout: $line"
done <"$FAKE_WGET_LOG"
grep -Fxq '8' "$TIMEOUT_LOG" || fail "expected an 8-second timeout"
head_line=$(awk '/--spider/ { print; exit }' "$FAKE_WGET_LOG")
[[ $head_line == *'--max-redirect=0'* ]] || fail "HEAD probe missing --max-redirect=0"
grep -Fq -- '-tls1_3' "$FAKE_OPENSSL_LOG" || fail "TLS probe missing TLS 1.3"
grep -Fq -- '-alpn h2' "$FAKE_OPENSSL_LOG" || fail "TLS probe missing ALPN h2"

if [[ ${TEST_EXPECT_GLOBALPING:-1} == 1 ]]; then
  jq -e --arg target "$expected_domain" '.type == "http" and .target == $target and .locations[0].country == "CN" and .measurementOptions.protocol == "HTTPS" and .measurementOptions.request.method == "HEAD"' "$FAKE_GLOBALPING_BODY_LOG" >/dev/null || fail "Globalping request body is wrong"
  grep -Fq 'api.globalping.io/v1/measurements' "$FAKE_WGET_LOG" || fail "missing Globalping POST"
fi

if [[ -n ${TEST_EXPECT_POLLS:-} ]]; then
  [[ $(count_lines 'api.globalping.io/v1/measurements/m1' "$FAKE_WGET_LOG") == "$TEST_EXPECT_POLLS" ]] || fail "expected $TEST_EXPECT_POLLS Globalping polls"
  if [[ $TEST_EXPECT_POLLS -gt 0 ]]; then
    grep -Fxq '5' "$TIMEOUT_LOG" || fail "Globalping poll missing 5-second timeout"
  fi
fi
if [[ ${TEST_EXPECT_IPINFO:-0} == 1 ]]; then
  grep -Fq 'ipinfo.io/203.0.113.5/country' "$FAKE_WGET_LOG" || fail "missing IP country lookup"
  grep -Fq 'ipinfo.io/203.0.113.5/country' "$FAKE_WGET_LOG" && grep -F 'ipinfo.io/203.0.113.5/country' "$FAKE_WGET_LOG" | grep -Fq -- '-T 8' || fail "IP country lookup missing 8-second timeout"
else
  if grep -Fq 'ipinfo.io/' "$FAKE_WGET_LOG"; then
    fail "unexpected IP country lookup"
  fi
fi
if [[ ${TEST_EXPECT_IP_TIMEOUT:-0} == 1 ]]; then
  grep -Fq 'ipinfo.io/203.0.113.5/country' "$TIMEOUT_ARGS_LOG" || fail "missing timed-out IP country lookup"
fi
if [[ ${TEST_EXPECT_STUCK_SLEEPS:-0} == 1 ]]; then
  [[ $(wc -l <"$FAKE_SLEEP_LOG") == 8 ]] || fail "expected 8 bounded poll sleeps"
fi

assert_read_only
echo "PASS: $TEST_SCENARIO"
CASE
}

run_tty_case() {
  local name=$1 input=$2 expected_rc=$3
  shift 3
  echo "--- $name"
  CASE_NAME=$name
  local log_dir="$workdir/tty-$name"
  mkdir -p "$log_dir"
  set +e
  tty_output=$(printf '%b' "$input" | env TEST_SCENARIO="$name" TEST_LOG_DIR="$log_dir" \
    CORE_FILE="$repo_root/src/core.sh" TEST_BIN="$fake_bin" TEST_SH_DIR="$repo_root" \
    PATH="$fake_bin:$PATH" "$@" \
    script -qec "bash '$workdir/sni-tty-case.sh'" /dev/null 2>&1)
  tty_rc=$?
  set -e
  [[ $tty_rc == "$expected_rc" ]] || fail "$name: expected exit $expected_rc, got $tty_rc"
}

assert_tty() {
  [[ $tty_output == *"$1"* ]] || fail "$CASE_NAME: missing output: $1"
}

assert_tty_not() {
  [[ $tty_output != *"$1"* ]] || fail "$CASE_NAME: unexpected output: $1"
}

rank_host() {
  awk -v want="$1" '$1 == want ")" { print $2; exit }' <<<"$tty_output"
}

assert_rank_shape() {
  awk '
    /当前地区本土推荐:/ { group="local"; next }
    /全球通用兜底池:/ { group="global"; next }
    $1 ~ /^[0-9]+\)$/ {
      n=$1
      sub(/\).*/, "", n)
      if (n != ++count) bad=1
      rtt=$(NF-1)+0
      if (group != "" && seen[group] && rtt < last[group]) bad=1
      last[group]=rtt
      seen[group]=1
      counts[group]++
    }
    END {
      if (bad || count != 14 || counts["local"] != 10 || counts["global"] != 4) exit 1
    }
  ' <<<"$tty_output" || fail "$CASE_NAME: ranking is not numbered consecutively or not RTT-ascending per group"
}

run_case all-pass 'https://Example.COM:443/path?x=1' 0 0 '' \
  TEST_GLOBALPING_MODE=ok TEST_IP_COUNTRY=US TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1 \
  TEST_EXPECT_DOMAIN=example.com TEST_EXPECT_OUTPUT='SNI 建议: example.com' TEST_ALL_FOUR_PASS=1
run_case all-pass-bare 'Example.COM' 0 0 '' \
  TEST_GLOBALPING_MODE=ok TEST_IP_COUNTRY=DE TEST_TLS_MODE=ok TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1 \
  TEST_EXPECT_DOMAIN=example.com TEST_ALL_FOUR_PASS=1
run_case tls12 'example.com' 1 0 'TLSv1.3 握手失败' \
  TEST_GLOBALPING_MODE=ok TEST_IP_COUNTRY=US TEST_TLS_MODE=tls12 TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1
run_case no-alpn 'example.com' 1 0 'ALPN 未协商 h2' \
  TEST_GLOBALPING_MODE=ok TEST_IP_COUNTRY=US TEST_TLS_MODE=no-alpn TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1
run_case tls-fail 'example.com' 1 0 'TLSv1.3 握手失败' \
  TEST_GLOBALPING_MODE=ok TEST_IP_COUNTRY=US TEST_TLS_MODE=fail TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1
run_case cf-ray 'example.com' 1 0 'Cloudflare' \
  TEST_GLOBALPING_MODE=ok TEST_IP_COUNTRY=US TEST_HEAD_MODE=custom TEST_HEAD_LINES='cf-ray: fake-ray-id' TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1
run_case cf-server 'example.com' 1 0 'Cloudflare' \
  TEST_GLOBALPING_MODE=ok TEST_IP_COUNTRY=US TEST_HEAD_MODE=custom TEST_HEAD_LINES='sErVeR: CLoUdFlArE' TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1
run_case edge-cloudfront 'example.com' 1 0 'AWS CloudFront' \
  TEST_GLOBALPING_MODE=ok TEST_IP_COUNTRY=US TEST_HEAD_MODE=custom TEST_HEAD_LINES='X-Cache: Hit from cloudfront' TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1
run_case edge-aws 'example.com' 1 0 'AWS 边缘托管' \
  TEST_GLOBALPING_MODE=ok TEST_IP_COUNTRY=US TEST_HEAD_MODE=custom TEST_HEAD_LINES='Server: AmazonS3' TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1
run_case edge-fastly 'example.com' 1 0 'Fastly' \
  TEST_GLOBALPING_MODE=ok TEST_IP_COUNTRY=US TEST_HEAD_MODE=custom TEST_HEAD_LINES='X-Fastly-Request-ID: fake-id' TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1
run_case edge-google 'example.com' 1 0 'Google Cloud CDN/GFE' \
  TEST_GLOBALPING_MODE=ok TEST_IP_COUNTRY=US TEST_HEAD_MODE=custom TEST_HEAD_LINES='Via: 1.1 google' TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1
run_case origin-varnish 'example.com' 0 0 '' \
  TEST_GLOBALPING_MODE=ok TEST_IP_COUNTRY=US TEST_HEAD_MODE=custom TEST_HEAD_LINES='Server: Varnish\nVia: 1.1 varnish\nX-Cache: HIT' TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1 TEST_ALL_FOUR_PASS=1
run_case origin-apache 'example.com' 0 0 '' \
  TEST_GLOBALPING_MODE=ok TEST_IP_COUNTRY=US TEST_HEAD_MODE=custom TEST_HEAD_LINES='Server: Apache/2.4.58' TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1 TEST_ALL_FOUR_PASS=1
run_case origin-litespeed 'example.com' 0 0 '' \
  TEST_GLOBALPING_MODE=ok TEST_IP_COUNTRY=US TEST_HEAD_MODE=custom TEST_HEAD_LINES='Server: LiteSpeed' TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1 TEST_ALL_FOUR_PASS=1
run_case origin-cache-miss 'example.com' 0 0 '' \
  TEST_GLOBALPING_MODE=ok TEST_IP_COUNTRY=US TEST_HEAD_MODE=custom TEST_HEAD_LINES='Via: 1.1 varnish\nX-Cache: MISS' TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1 TEST_ALL_FOUR_PASS=1
run_case head-fail 'example.com' 1 0 'HEAD 请求失败' \
  TEST_GLOBALPING_MODE=ok TEST_IP_COUNTRY=US TEST_HEAD_MODE=fail TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1
run_case cn-cdn 'example.com' 1 0 '中国境内 CDN' \
  TEST_GLOBALPING_MODE=ok TEST_IP_COUNTRY=CN TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1
run_case unreachable 'example.com' 1 1 '中国大陆不可直连' \
  TEST_GLOBALPING_MODE=unreachable TEST_EXPECT_POLLS=1
run_case degrade-postfail 'example.com' 0 1 '' \
  TEST_GLOBALPING_MODE=postfail TEST_EXPECT_GLOBALPING=0 TEST_EXPECT_POLLS=0
run_case degrade-ratelimit 'example.com' 0 1 '' \
  TEST_GLOBALPING_MODE=ratelimit TEST_EXPECT_GLOBALPING=0 TEST_EXPECT_POLLS=0
run_case degrade-timeout 'example.com' 0 1 '' \
  TEST_GLOBALPING_MODE=ok TEST_TIMEOUT_URL=api.globalping.io TEST_EXPECT_GLOBALPING=0 TEST_EXPECT_POLLS=0
run_case degrade-stuck 'example.com' 0 1 '' \
  TEST_GLOBALPING_MODE=stuck TEST_EXPECT_POLLS=8 TEST_EXPECT_STUCK_SLEEPS=1
run_case degrade-pollfail 'example.com' 0 1 '' \
  TEST_GLOBALPING_MODE=pollfail TEST_EXPECT_POLLS=1
run_case degrade-empty 'example.com' 0 1 '' \
  TEST_GLOBALPING_MODE=empty TEST_EXPECT_GLOBALPING=0 TEST_EXPECT_POLLS=0
run_case degrade-noid 'example.com' 0 1 '' \
  TEST_GLOBALPING_MODE=noid TEST_EXPECT_GLOBALPING=0 TEST_EXPECT_POLLS=0
run_case degrade-badid 'example.com' 0 1 '' \
  TEST_GLOBALPING_MODE=badid TEST_EXPECT_GLOBALPING=0 TEST_EXPECT_POLLS=0
run_case degrade-noresults 'example.com' 0 1 '' \
  TEST_GLOBALPING_MODE=noresults TEST_EXPECT_POLLS=1
run_case degrade-noip 'example.com' 0 1 '' \
  TEST_GLOBALPING_MODE=noip TEST_EXPECT_POLLS=1
run_case degrade-ipfail 'example.com' 0 1 '' \
  TEST_GLOBALPING_MODE=ok TEST_IP_LOOKUP_MODE=fail TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1
run_case degrade-iptimeout 'example.com' 0 1 '' \
  TEST_GLOBALPING_MODE=ok TEST_TIMEOUT_URL=ipinfo.io TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=0 TEST_EXPECT_IP_TIMEOUT=1
run_case degrade-ipempty 'example.com' 0 1 '' \
  TEST_GLOBALPING_MODE=ok TEST_IP_LOOKUP_MODE=empty TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1
run_case degrade-local-risk 'example.com' 1 1 'TLSv1.3 握手失败' \
  TEST_GLOBALPING_MODE=postfail TEST_TLS_MODE=tls12 TEST_EXPECT_GLOBALPING=0 TEST_EXPECT_POLLS=0
run_case pass-nul-bytes 'example.com' 0 0 '' \
  TEST_GLOBALPING_MODE=ok TEST_IP_COUNTRY=US TEST_TLS_MODE=ok-nul TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1 TEST_ALL_FOUR_PASS=1
run_case risk-tls-nonzero-with-output 'example.com' 1 0 'TLSv1.3 握手失败' \
  TEST_GLOBALPING_MODE=ok TEST_IP_COUNTRY=US TEST_TLS_MODE=fail-with-tls13 TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1
run_case tls13-summary-new 'example.com' 0 0 '' \
  TEST_GLOBALPING_MODE=ok TEST_IP_COUNTRY=US TEST_TLS_MODE=tls13-summary-new TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1 TEST_ALL_FOUR_PASS=1
run_case tls13-summary-reused 'example.com' 0 0 '' \
  TEST_GLOBALPING_MODE=ok TEST_IP_COUNTRY=US TEST_TLS_MODE=tls13-summary-reused TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1 TEST_ALL_FOUR_PASS=1
run_case tls12-summary 'example.com' 1 0 'TLSv1.3 握手失败' \
  TEST_GLOBALPING_MODE=ok TEST_IP_COUNTRY=US TEST_TLS_MODE=tls12-summary TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1
run_case tls13-summary-no-alpn 'example.com' 1 0 'ALPN 未协商 h2' \
  TEST_GLOBALPING_MODE=ok TEST_IP_COUNTRY=US TEST_TLS_MODE=tls13-summary-no-alpn TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1
run_case tls13-summary-none 'example.com' 1 0 'TLSv1.3 握手失败' \
  TEST_GLOBALPING_MODE=ok TEST_IP_COUNTRY=US TEST_TLS_MODE=tls13-summary-none TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1
run_case tls13-summary-midline 'example.com' 1 0 'TLSv1.3 握手失败' \
  TEST_GLOBALPING_MODE=ok TEST_IP_COUNTRY=US TEST_TLS_MODE=tls13-summary-midline TEST_EXPECT_POLLS=1 TEST_EXPECT_IPINFO=1

run_case auto-ok '' 0 0 '' \
  TEST_IP_COUNTRY=US TEST_GLOBALPING_MODE=ok
run_case auto-all-fail '' 1 0 '' \
  TEST_HEAD_MODE=fail TEST_TLS_DELAY_MS=1

run_case invalid-no-dot 'not-a-domain' 1 0 '缺少点分隔的顶级域名' \
  TEST_EXPECT_NO_NETWORK=1
run_case invalid-leading-hyphen '-bad.example.com' 1 0 '不能以连字符' \
  TEST_EXPECT_NO_NETWORK=1
run_case invalid-trailing-hyphen 'bad-.example.com' 1 0 '不能以连字符' \
  TEST_EXPECT_NO_NETWORK=1
run_case invalid-leading-dot '.bad.example.com' 1 0 '不能以点开头' \
  TEST_EXPECT_NO_NETWORK=1
run_case invalid-trailing-dot 'bad.example.com.' 1 0 '不能以点开头' \
  TEST_EXPECT_NO_NETWORK=1
run_case invalid-double-dot 'bad..example.com' 1 0 '连续的点' \
  TEST_EXPECT_NO_NETWORK=1
run_case invalid-underscore 'bad_domain.example.com' 1 0 '仅允许' \
  TEST_EXPECT_NO_NETWORK=1
run_case invalid-whitespace '   ' 1 0 '域名不能为空' \
  TEST_EXPECT_NO_NETWORK=1

run_case sb-sni-unaffected '' 0 0 '' TEST_EXPECT_NO_NETWORK=1

tty_common_env=(
  TEST_IP_COUNTRY=US
  TEST_GLOBALPING_MODE=ok
)

run_tty_case tty-default '\nq\n' 0 "${tty_common_env[@]}"
assert_tty 'SNI 测速排行'
assert_tty '当前地区本土推荐'
assert_tty '全球通用兜底池'
assert_rank_shape
tty_host1=$(rank_host 1)
tty_host6=$(rank_host 6)
[[ $tty_host1 && $tty_host6 ]] || fail "tty-default: missing ranked candidates"
assert_tty "SNI 四重体检: $tty_host1"
assert_tty "SNI 建议: $tty_host1"
assert_tty_not '自动选择延迟最低的候选'

run_tty_case tty-number '6\nq\n' 0 "${tty_common_env[@]}"
tty_host1=$(rank_host 1)
tty_host6=$(rank_host 6)
assert_tty "SNI 四重体检: $tty_host6"
assert_tty_not "SNI 四重体检: $tty_host1"

run_tty_case tty-custom 'HTTPS://Custom.Example.COM:443/x\nq\n' 0 "${tty_common_env[@]}"
assert_tty 'SNI 四重体检: custom.example.com'
assert_tty 'SNI 建议: custom.example.com'
jq -e '.target == "custom.example.com"' "$workdir/tty-tty-custom/globalping-body.log" >/dev/null || fail "custom domain was not quad-checked"

run_tty_case tty-loop '1\n2\n0\n' 0 "${tty_common_env[@]}"
tty_host1=$(rank_host 1)
tty_host2=$(rank_host 2)
assert_tty "SNI 四重体检: $tty_host1"
assert_tty "SNI 四重体检: $tty_host2"

run_tty_case tty-quit-q 'q\n' 0 "${tty_common_env[@]}"
assert_tty '请输入编号'
assert_tty_not 'SNI 四重体检'

run_tty_case tty-quit-zero '0\n' 0 "${tty_common_env[@]}"
assert_tty '请输入编号'
assert_tty_not 'SNI 四重体检'

run_tty_case menu-entry-q '6\nq\n\n0\n' 0 "${tty_common_env[@]}"
assert_tty 'REALITY SNI 测速与体检'
assert_tty 'SNI 测速排行'
assert_tty '按回车返回菜单。'
[[ $(grep -Fc '请选择系统设置' <<<"$tty_output") -ge 2 ]] || fail "menu did not redraw after leaving the SNI entry"

run_tty_case menu-entry-zero '6\n0\n\n0\n' 0 "${tty_common_env[@]}"
assert_tty 'REALITY SNI 测速与体检'
assert_tty 'SNI 测速排行'
assert_tty '按回车返回菜单。'

echo 'All SNI check tests passed.'
