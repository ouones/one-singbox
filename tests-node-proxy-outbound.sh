#!/usr/bin/env bash
set -o pipefail

repo_root=$(cd "$(dirname "$0")" && pwd)
workdir=$(mktemp -d)
cleanup() {
    rm -rf "$workdir"
}
trap cleanup EXIT

fake_bin="$workdir/bin"
mkdir -p "$fake_bin"

cat >"$fake_bin/sing-box" <<'FAKE_CORE'
#!/usr/bin/env bash
if [[ $1 == version ]]; then
    printf 'sing-box version %s\n\nEnvironment: go1.26.7 linux/amd64\nTags: %s\n' \
        "${FAKE_CORE_VERSION:-1.14.0}" "${FAKE_CORE_TAGS:-with_gvisor,with_quic,with_utls}"
    exit 0
fi
if [[ $1 == check ]]; then
    printf '%s\n' "$*" >>"$FAKE_CORE_LOG"
    config=
    conf_dir=
    while [[ $# -gt 0 ]]; do
        case $1 in
        -c) config=$2; shift 2 ;;
        -C) conf_dir=$2; shift 2 ;;
        *) shift ;;
        esac
    done
    [[ $config && -f $config ]] || exit 2
    [[ ! $conf_dir || -d $conf_dir ]] || exit 2
    [[ $config != "$is_config_json" ]] || exit 3
    if [[ ${TEST_REJECT_CHECK:-0} == 1 ]]; then
        printf '%s\n' "${TEST_CHECK_ERROR:-synthetic config check failure}" >&2
        exit 1
    fi
    jq -e 'type == "object" and ((.outbounds // []) | type == "array") and ((.inbounds // []) | type == "array")' "$config" >/dev/null || exit 4
    if [[ $conf_dir ]]; then
        shopt -s nullglob
        for file in "$conf_dir"/*.json; do
            jq -e . "$file" >/dev/null || exit 5
        done
    fi
    if [[ ${TEST_REJECT_GRPC_CHECK:-0} == 1 ]] && jq -e '[.outbounds[]? | select(.transport.type == "grpc")] | length > 0' "$config" >/dev/null; then
        printf '%s\n' 'missing gRPC transport capability' >&2
        exit 6
    fi
fi
FAKE_CORE
chmod +x "$fake_bin/sing-box"

cat >"$fake_bin/systemctl" <<'FAKE_SYSTEMCTL'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$SERVICE_LOG"
case $1 in
restart)
    count=0
    [[ -f $RESTART_COUNT_FILE ]] && read -r count <"$RESTART_COUNT_FILE"
    count=$((count + 1))
    printf '%s\n' "$count" >"$RESTART_COUNT_FILE"
    if [[ $count == 1 && ${RESTART_BLOCK_MARKER:-} ]]; then
        : >"$RESTART_BLOCK_MARKER"
        exit 1
    fi
    [[ ,${RESTART_FAIL_AT:-0}, != *,$count,* ]] || exit 1
    ;;
is-active)
    [[ ${SERVICE_ACTIVE:-1} == 1 ]] || exit 1
    ;;
show)
    printf '%s\n' "${SERVICE_PID:-4321}"
    ;;
esac
FAKE_SYSTEMCTL
chmod +x "$fake_bin/systemctl"

cat >"$fake_bin/rc-service" <<'FAKE_OPENRC'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$SERVICE_LOG"
case $2 in
restart)
    count=0
    [[ -f $RESTART_COUNT_FILE ]] && read -r count <"$RESTART_COUNT_FILE"
    count=$((count + 1))
    printf '%s\n' "$count" >"$RESTART_COUNT_FILE"
    [[ ,${RESTART_FAIL_AT:-0}, != *,$count,* ]] || exit 1
    ;;
status)
    [[ ${SERVICE_ACTIVE:-1} == 1 ]]
    ;;
esac
FAKE_OPENRC
chmod +x "$fake_bin/rc-service"

cat >"$fake_bin/sleep" <<'FAKE_SLEEP'
#!/usr/bin/env bash
exit 0
FAKE_SLEEP
chmod +x "$fake_bin/sleep"

fail() {
    echo "FAIL: $1"
    exit 1
}

run_core_case() {
    local core_file=$1 scenario=$2
    CORE_FILE="$core_file" TEST_SCENARIO="$scenario" FAKE_CORE="$fake_bin/sing-box" PATH="$fake_bin:$PATH" bash <<'CASE'
set -o pipefail

fail() {
    echo "FAIL(${CORE_FILE}): $1"
    exit 1
}

case_dir=$(mktemp -d)
cleanup() {
    rm -rf "$case_dir"
}
trap cleanup EXIT

source "$CORE_FILE"
is_core_dir="$case_dir/core"

is_conf_dir="$case_dir/conf"
is_config_json="$case_dir/config.json"
is_core_bin="$FAKE_CORE"
is_core_ver=1.14.0
is_dont_show_info=1
is_no_manage_msg=1
export ip=203.0.113.10 is_dont_get_ip=1
mkdir -p "$is_conf_dir/.quan-meta"

export SERVICE_LOG="$case_dir/service.log"
export RESTART_COUNT_FILE="$case_dir/restart-count"
export FAKE_CORE_LOG="$case_dir/core-check.log"
: >"$SERVICE_LOG"
: >"$FAKE_CORE_LOG"

cat >"$is_conf_dir/node-one.json" <<'EOF'
{"inbounds":[{"tag":"node-one.json","type":"shadowsocks","listen":"::","listen_port":12345,"method":"aes-128-gcm","password":"local-password"}]}
EOF
jq -n '{node_name:"local-node",entry_addr:"edge.example.com",outbound_mode:"V4优先",custom:"preserve"}' >"$is_conf_dir/.quan-meta/node-one.json.meta.json"
meta_file="$is_conf_dir/.quan-meta/node-one.json.meta.json"
cat >"$is_config_json" <<'EOF'
{"dns":{},"route":{"default_domain_resolver":"local","rules":[{"action":"resolve","domain":["example.com"]},{"action":"hijack-dns","protocol":"dns"},{"action":"route","outbound":"direct"}]},"outbounds":[{"tag":"direct","type":"direct"},{"tag":"custom","type":"direct"}]}
EOF

ss_auth=$(printf '%s' 'aes-128-gcm:secret' | base64 | tr -d '\n')
ss_uri="ss://${ss_auth}@127.0.0.1:8388#Upstream"

restart_count() {
    grep -c '^restart ' "$SERVICE_LOG" 2>/dev/null || true
}

case $TEST_SCENARIO in
happy)
    ;;
unified-parser)
    local_result_json=
    parse_share_link "$ss_uri" local_result_json || fail "unified SS share-link parser should accept a valid link"
    jq -e '
        .ok == true
        and .type == "shadowsocks"
        and .name == "Upstream"
        and .config.type == "shadowsocks"
        and .config.server == "127.0.0.1"
        and .config.server_port == 8388
        and .error == null
    ' <<<"$local_result_json" >/dev/null || fail "unified SS result should expose type, name, config, and no error: $local_result_json"

    vless_uuid=550e8400-e29b-41d4-a716-446655440000
    parse_share_link "vless://${vless_uuid}@vless.example.com:443?security=none#VLESS-Upstream" local_result_json || fail "unified VLESS share-link parser should accept a valid link"
    jq -e '
        .ok == true
        and .type == "vless"
        and .name == "VLESS-Upstream"
        and .config.type == "vless"
        and .config.uuid == "550e8400-e29b-41d4-a716-446655440000"
        and .error == null
    ' <<<"$local_result_json" >/dev/null || fail "unified VLESS result should expose type, name, config, and no error: $local_result_json"

    if parse_share_link 'http://bad' local_result_json; then
        fail "unified parser should reject unsupported schemes"
    fi
    jq -e '.ok == false and .name == "" and (.config == null) and (.error | contains("仅支持"))' <<<"$local_result_json" >/dev/null || fail "unified parser should return a user-visible unsupported-scheme error: $local_result_json"
    [[ -z $outbound_proxy_config_json && -z $outbound_proxy_name && -z $outbound_proxy_json ]] || fail "failed share-link parse left stale protocol globals"

    if parse_share_link 'ss://aes-128-gcm:secret@127.0.0.1:8388?remark=one&remark=two' local_result_json; then
        fail "unified parser should reject duplicate parameters"
    fi
    jq -e '.ok == false and (.error | contains("重复")) and (.config == null)' <<<"$local_result_json" >/dev/null || fail "unified parser should return a user-visible duplicate-parameter error: $local_result_json"

    if parse_share_link 'ss://aes-128-gcm:bad%GGsecret@127.0.0.1:8388' local_result_json; then
        fail "unified parser should reject invalid percent encoding"
    fi
    jq -e '.ok == false and (.error | contains("百分号")) and (.config == null)' <<<"$local_result_json" >/dev/null || fail "unified parser should return a user-visible percent-encoding error: $local_result_json"

    if parse_share_link "vless://${vless_uuid}@vless.example.com:443?security=none&unknown=1" local_result_json; then
        fail "unified parser should reject unsupported VLESS parameters"
    fi
    jq -e '.ok == false and (.error | contains("不支持")) and (.config == null)' <<<"$local_result_json" >/dev/null || fail "unified parser should return a user-visible unsupported-parameter error: $local_result_json"
    exit 0
    ;;
parser-ss2022)
    key_one=$(printf '%s' '1234567890123456' | base64 | tr -d '\n')
    key_two=$(printf '%s' 'abcdefghijklmnop' | base64 | tr -d '\n')
    method=2022-blake3-aes-128-gcm
    multi_password="$key_one:$key_two"
    valid_auth=$(printf '%s:%s' "$method" "$multi_password" | base64 | tr -d '\n')
    parse_proxy_uri ss "ss://${valid_auth}@127.0.0.1:8388#TwoKeys" || fail "SS2022 multi-key password should be accepted"
    [[ $(jq -r '.password' <<<"$outbound_proxy_config_json") == "$multi_password" ]] || fail "SS2022 multi-key password must not be truncated"
    invalid_key="${key_one%%=*}!"
    invalid_auth=$(printf '%s:%s' "$method" "$invalid_key:$key_two" | base64 | tr -d '\n')
    if parse_proxy_uri ss "ss://${invalid_auth}@127.0.0.1:8388#InvalidKey"; then
        fail "SS2022 key with invalid trailing Base64 must be rejected"
    fi
    ss_uri="ss://${valid_auth}@127.0.0.1:8388#TwoKeys"
    change_output=$(printf '5\n%s\n' "$ss_uri" | change node-one.json outbound 2>&1)
    [[ $change_output == *"配置已应用"* ]] || fail "SS2022 multi-key link should apply through the menu: $change_output"
    jq -e --arg password "$multi_password" '.outbound_proxy.config.method == "2022-blake3-aes-128-gcm" and .outbound_proxy.config.password == $password' "$meta_file" >/dev/null || fail "SS2022 multi-key password should be stored without truncation"
    jq -e --arg password "$multi_password" '.outbounds[] | select(.tag == "managed_node_ss_node-one_json") | .method == "2022-blake3-aes-128-gcm" and .password == $password' "$is_config_json" >/dev/null || fail "SS2022 multi-key password should reach the runtime outbound"
    [[ $change_output != *"$multi_password"* && $change_output != *"ss://"* ]] || fail "SS2022 link credentials must not be echoed"
    exit 0
    ;;
ss-import-encoding)
    auth=$(printf '%s' 'aes-128-gcm:💩' | base64 | tr '+/' '-_' | tr -d '=\n')
    ss_uri="ss://${auth}@node.example:8388/#中文+Name%20one"
    change_output=$(printf '5\n%s\n' "$ss_uri" | change node-one.json outbound 2>&1)
    [[ $change_output == *"配置已应用"* && $change_output == *"Shadowsocks 代理出站 (中文+Name one)"* ]] || fail "Base64URL credentials and an encoded display name should import: $change_output"
    jq -e '.outbound_proxy.name == "中文+Name one" and .outbound_proxy.config.server == "node.example" and .outbound_proxy.config.server_port == 8388 and .outbound_proxy.config.password == "💩"' "$meta_file" >/dev/null || fail "Base64URL credentials should preserve the decoded SS fields"
    jq -e '.outbounds[] | select(.tag == "managed_node_ss_node-one_json") | .server == "node.example" and .server_port == 8388 and .password == "💩"' "$is_config_json" >/dev/null || fail "Base64URL credentials should reach the runtime outbound"
    ss_uri='ss://aes-256-gcm:p%3Aass%2B%2525%26%3D@127.0.0.1:443/?plugin=&remarks=R%2B%20%26%3DName'
    change_output=$(printf '5\n%s\n' "$ss_uri" | change node-one.json outbound 2>&1)
    [[ $change_output == *"配置已应用"* && $change_output == *"Shadowsocks 代理出站 (R+ &=Name)"* ]] || fail "percent-encoded plaintext credentials and remarks should import: $change_output"
    jq -e '.outbound_proxy.name == "R+ &=Name" and .outbound_proxy.config.server == "127.0.0.1" and .outbound_proxy.config.server_port == 443 and .outbound_proxy.config.password == "p:ass+%25&="' "$meta_file" >/dev/null || fail "plaintext credentials should split at the first colon and decode exactly once"
    jq -e '.outbounds[] | select(.tag == "managed_node_ss_node-one_json") | .password == "p:ass+%25&="' "$is_config_json" >/dev/null || fail "plaintext credentials should be saved to runtime JSON"
    [[ $change_output != *"p:ass"* && $change_output != *"ss://"* ]] || fail "SS credentials must not be echoed"
    ss_uri='ss://aes-128-gcm:ipv6-secret@[2001:db8::1]:8388/'
    change_output=$(printf '5\n%s\n' "$ss_uri" | change node-one.json outbound 2>&1)
    [[ $change_output == *"配置已应用"* && $change_output == *"Shadowsocks 代理出站 ([2001:db8::1]:8388)"* ]] || fail "unnamed IPv6 SS should display a bracketed endpoint: $change_output"
    [[ $change_output != *"ipv6-secret"* && $change_output != *"ss://"* ]] || fail "IPv6 SS credentials must not be echoed"
    exit 0
    ;;
ss-import-invalid)
    change_output=$(printf '5\n%s\n' "$ss_uri" | change node-one.json outbound 2>&1)
    [[ $change_output == *"配置已应用"* ]] || fail "setup SS application failed: $change_output"
    cp "$meta_file" "$case_dir/meta.before"
    cp "$is_config_json" "$case_dir/config.before"
    nul_auth=$(printf 'aes-128-gcm:bad\000secret' | base64 | tr -d '\n')
    invalid_auth=$(printf '%s' 'aes-128-gcm:bad-secret' | base64 | tr -d '\n')!
    for bad_uri in \
        'ss://aes-128-gcm:bad-secret@127.0.0.1:8388?plugin=obfs-local' \
        'ss://aes-128-gcm:bad-secret@127.0.0.1:8388?unknown=1' \
        'ss://aes-128-gcm:bad-secret@127.0.0.1:65536' \
        'ss://aes-128-gcm:bad-secret@127.0.0.1:8388?plugin=&plugin=' \
        'ss://aes-128-gcm:bad%GGsecret@127.0.0.1:8388' \
        'ss://aes-128-gcm:bad-secret@127.0.0.1:8388?remarks=%00' \
        'ss://aes-128-gcm:bad-secret@127.0.0.1:8388?remark=&remarks=Name' \
        "ss://${invalid_auth}@127.0.0.1:8388" \
        'ss://aes-128-gcm:bad-secret@127.0.0.1:8388#Bad%' \
        'ss://aes-128-gcm:bad%00secret@127.0.0.1:8388' \
        'ss://aes-128-gcm:bad-secret@127.0.0.1:8388#Bad%00Name' \
        "ss://${nul_auth}@127.0.0.1:8388" \
        'vless://bad-secret@127.0.0.1:8388'; do
        if change_output=$(printf '5\n%s\n' "$bad_uri" | change node-one.json outbound 2>&1); then
            fail "invalid SS URI should be rejected: $bad_uri"
        fi
        [[ $change_output != *"bad-secret"* && $change_output != *"bad%00secret"* ]] || fail "invalid SS credentials must not be echoed"
        cmp -s "$case_dir/meta.before" "$meta_file" || fail "invalid SS URI must preserve metadata"
        cmp -s "$case_dir/config.before" "$is_config_json" || fail "invalid SS URI must preserve runtime config"
    done
    [[ $change_output == *"仅支持单条 ss://"* ]] || fail "wrong scheme should be explained: $change_output"
    overflow_uri='ss://aes-128-gcm:secret@127.0.0.1:18446744073709560004#Overflow'
    if change_output=$(printf '5\n%s\n' "$overflow_uri" | change node-one.json outbound 2>&1); then
        fail "overflowing SS port should be rejected"
    fi
    [[ $change_output == *"端口"* ]] || fail "overflowing SS port should be identified: $change_output"
    cmp -s "$case_dir/meta.before" "$meta_file" || fail "overflowing SS port must preserve metadata"
    cmp -s "$case_dir/config.before" "$is_config_json" || fail "overflowing SS port must preserve runtime config"
    [[ $(restart_count) == 1 ]] || fail "invalid SS URIs must not restart the service"
    change_output=$(printf '5\n%s\n' 'ss://aes-128-gcm:bad-secret@127.0.0.1:8388?unknown=1' | change node-one.json outbound 2>&1 || true)
    [[ $change_output == *"不支持的参数: unknown"* ]] || fail "unknown SS query parameter should be identified: $change_output"
    change_output=$(printf '5\n%s\n' 'ss://aes-128-gcm:bad-secret@127.0.0.1:8388?plugin=obfs-local' | change node-one.json outbound 2>&1 || true)
    [[ $change_output == *"plugin"* && $change_output == *"暂不支持"* ]] || fail "unsupported SS plugin should be identified: $change_output"
    change_output=$(printf '5\n%s\n' 'ss://aes-128-gcm:bad-secret@127.0.0.1:8388?remark=&remarks=Name' | change node-one.json outbound 2>&1 || true)
    [[ $change_output == *"remark 和 remarks 参数值冲突"* ]] || fail "conflicting display aliases should be identified: $change_output"
    cmp -s "$case_dir/meta.before" "$meta_file" || fail "SS parameter errors must preserve metadata"
    cmp -s "$case_dir/config.before" "$is_config_json" || fail "SS parameter errors must preserve runtime config"
    [[ $(restart_count) == 1 ]] || fail "SS parameter errors must not restart the service"
    exit 0
    ;;
vless-display-escaped-name)
    escaped_name_uri='vless://550e8400-e29b-41d4-a716-446655440000@tls.example.com:443?security=tls&insecure=1#foo%5Cc'
    change_output=$(printf '6\n%s\n' "$escaped_name_uri" | change node-one.json outbound 2>&1) || fail "VLESS with a literal backslash in its name should apply: $change_output"
    [[ $change_output == *'VLESS 代理出站 (foo\c)，跳过 TLS 证书校验'* ]] || fail "VLESS success display should preserve a literal backslash and certificate status: $change_output"
    change_output=$(printf '3\n' | change node-one.json outbound 2>&1) || fail "opening the outbound menu should still work: $change_output"
    [[ $change_output == *'当前节点出站方式: VLESS 代理出站 (foo\c)，跳过 TLS 证书校验'* ]] || fail "outbound menu should preserve a literal backslash and certificate status: $change_output"
    exit 0
    ;;
vless-pcs-hex-compat)
    shopt -u patsub_replacement 2>/dev/null || true
    is_core_ver=1.15.0-alpha.13
    parse_proxy_uri vless 'vless://550e8400-e29b-41d4-a716-446655440000@vless.example.com:443?security=tls&pcs=3031323334353637383961626364656630313233343536373839616263646566' || fail "64-character hexadecimal certificate pin should parse without patsub_replacement"
    jq -e '.tls.certificate_sha256 == ["MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY="]' <<<"$outbound_proxy_config_json" >/dev/null || fail "hexadecimal certificate pin should normalize to the exact 32-byte Base64 digest"
    exit 0
    ;;
vless-check-diagnostics)
    cp "$meta_file" "$case_dir/meta.before"
    cp "$is_config_json" "$case_dir/config.before"
    export TEST_REJECT_CHECK=1 TEST_CHECK_ERROR='synthetic full config check failure \c tail'
    if change_output=$(printf '5\n%s\n' "$ss_uri" | change node-one.json outbound 2>&1); then
        fail "a rejected full config check should fail the menu operation"
    fi
    unset TEST_REJECT_CHECK TEST_CHECK_ERROR
    [[ $change_output == *"完整配置校验失败"* && $change_output == *'synthetic full config check failure \c tail'* ]] || fail "full config check failure should include the checker diagnostic literally: $change_output"
    cmp -s "$case_dir/meta.before" "$meta_file" || fail "full config check failure must preserve metadata"
    cmp -s "$case_dir/config.before" "$is_config_json" || fail "full config check failure must preserve runtime config"

    grpc_uri='vless://550e8400-e29b-41d4-a716-446655440000@grpc.example.com:443?type=grpc&security=tls'
    export TEST_REJECT_GRPC_CHECK=1
    if change_output=$(printf '6\n%s\n' "$grpc_uri" | change node-one.json outbound 2>&1); then
        fail "a core without gRPC support should reject the candidate"
    fi
    unset TEST_REJECT_GRPC_CHECK
    [[ $change_output == *"完整配置校验失败"* && $change_output == *"missing gRPC transport capability"* ]] || fail "missing gRPC support should be identified from the checker diagnostic: $change_output"
    cmp -s "$case_dir/meta.before" "$meta_file" || fail "missing gRPC support must preserve metadata"
    cmp -s "$case_dir/config.before" "$is_config_json" || fail "missing gRPC support must preserve runtime config"

    quic_uri='vless://550e8400-e29b-41d4-a716-446655440000@quic.example.com:443?type=quic&security=tls'
    export TEST_REJECT_CHECK=1 TEST_CHECK_ERROR=$'warning: experimental QUIC support\nmissing QUIC transport capability'
    if change_output=$(printf '6\n%s\n' "$quic_uri" | change node-one.json outbound 2>&1); then
        fail "a core without QUIC support should reject the candidate"
    fi
    unset TEST_REJECT_CHECK TEST_CHECK_ERROR
    [[ $change_output == *"完整配置校验失败"* && $change_output == *"missing QUIC transport capability"* ]] || fail "missing QUIC support should be identified from the checker diagnostic: $change_output"
    cmp -s "$case_dir/meta.before" "$meta_file" || fail "missing QUIC support must preserve metadata"
    cmp -s "$case_dir/config.before" "$is_config_json" || fail "missing QUIC support must preserve runtime config"
    [[ $(restart_count) == 0 ]] || fail "failed full checks must not restart the service"
    exit 0
    ;;
parser-ss-encoding)
    parse_proxy_uri ss 'ss://aes-128-gcm:p%2B%25%26%3D@[2001:db8::1]:8388?remark=R%2B%20%26&remarks=R%2B%20%26#N%2B%20M' || fail "SS parser should accept escaped credentials, bracketed IPv6, and display parameters (server=$uri_server port=$uri_port query=$uri_query_json)"
    jq -e '.server == "2001:db8::1" and .server_port == 8388 and (.server_port | type == "number") and .password == "p+%&="' <<<"$outbound_proxy_config_json" >/dev/null || fail "SS parser should decode credentials once and preserve IPv6 as an unbracketed server"
    [[ $outbound_proxy_name == 'N+ M' ]] || fail "SS fragment should take precedence and preserve plus as a literal plus"
    jq -cn --arg name "$outbound_proxy_name" --argjson config "$outbound_proxy_config_json" '{outbound_mode:"SS 出站",outbound_proxy:{name:$name,config:$config}}' >"$meta_file"
    sync_runtime_node_outbound_modes || fail "IPv6 upstream should synchronize: $runtime_sync_error"
    jq -e '.outbounds[] | select(.tag == "managed_node_ss_node-one_json") | .server == "2001:db8::1" and (has("domain_resolver") | not)' "$is_config_json" >/dev/null || fail "IPv6 upstream should be emitted without a domain resolver"
    parse_ss_uri_for_outbound 'ss://aes-128-gcm:compatibility-secret@127.0.0.1:8388#LegacyWrapper' || fail "parse_ss_uri_for_outbound compatibility wrapper should keep working"
    [[ $outbound_proxy_name == 'LegacyWrapper' && $(jq -r '.password' <<<"$outbound_proxy_config_json") == 'compatibility-secret' ]] || fail "legacy SS parser wrapper should return the same normalized result"
    if parse_proxy_uri ss 'ss://aes-128-gcm:secret@[1:2:3:4:5:6:7:8:9]:8388'; then
        fail "SS parser must reject IPv6 addresses with too many groups"
    fi
    if parse_proxy_uri ss 'ss://aes-128-gcm:secret@127.0.0.1:8388?plugin=obfs-local'; then
        fail "SS plugin parameters must be rejected"
    fi
    if parse_proxy_uri ss 'ss://aes-128-gcm:secret@127.0.0.1:8388#Bad%'; then
        fail "malformed percent escape in SS name must be rejected"
    fi
    parse_proxy_uri ss 'ss://aes-128-gcm:secret@127.0.0.1:00080' || fail "SS parser should accept a decimal port with leading zeros"
    [[ $(jq -r '.server_port' <<<"$outbound_proxy_config_json") == 80 ]] || fail "SS parser should normalize a decimal port with leading zeros"
    exit 0
    ;;
vless-menu)
    vless_uuid=550e8400-e29b-41d4-a716-446655440000
    vless_pbk=$(printf '%s' '01234567890123456789012345678901' | base64 | tr '+/' '-_' | tr -d '=\n')
    [[ ${TEST_VLESS_PUBLIC_KEY:-} ]] && vless_pbk=$TEST_VLESS_PUBLIC_KEY
    parse_proxy_uri vless "vless://$vless_uuid@default.example.com:443/" || fail "VLESS defaults should accept TCP, no encryption, and no security"
    jq -e '.type == "vless" and .server == "default.example.com" and .server_port == 443 and .tls == null and .transport == null and .network == null and .packet_encoding == null' <<<"$outbound_proxy_config_json" >/dev/null || fail "VLESS omitted parameters should use native defaults without adding transport or a TCP-only restriction"
    parse_proxy_uri vless "vless://$vless_uuid@default.example.com:443?remark=Query+Name&remarks=Query+Name#Fragment+Name" || fail "VLESS display remark aliases should parse"
    [[ $outbound_proxy_name == 'Fragment+Name' ]] || fail "VLESS fragment should take precedence and plus should remain literal"
    parse_proxy_uri vless "vless://$vless_uuid@default.example.com:443?remarks=Query+Name" || fail "VLESS remarks should provide a display name when no fragment is present"
    [[ $outbound_proxy_name == 'Query+Name' ]] || fail "VLESS query remark should preserve plus instead of decoding it as a space"
    parse_proxy_uri vless "vless://$vless_uuid@[2001:db8::2]:443?encryption=none&type=raw&security=none&packetEncoding=none#VLESS%20%E8%8A%82%E7%82%B9" || fail "VLESS TCP/raw with encryption=none and packetEncoding=none should parse"
    jq -e '.type == "vless" and .server == "2001:db8::2" and .server_port == 443 and (.server_port | type == "number") and .uuid == "'"$vless_uuid"'" and .packet_encoding == "" and (has("transport") | not) and (has("network") | not) and (has("tls") | not)' <<<"$outbound_proxy_config_json" >/dev/null || fail "VLESS raw should normalize to an unwrapped VLESS outbound without a TCP-only restriction"
    [[ $outbound_proxy_name == 'VLESS 节点' ]] || fail "VLESS fragment should decode UTF-8 and preserve the display name"
    parse_proxy_uri vless "vless://$vless_uuid@[2001:db8::2]:443?security=none&packetEncoding=none&packet_encoding=#PacketAliases" || fail "packetEncoding none and an empty alias should normalize to the same explicit empty value"
    [[ $(jq -r '.packet_encoding' <<<"$outbound_proxy_config_json") == '' ]] || fail "explicitly disabled packet encoding should remain an empty native string"
    if [[ ${TEST_VLESS_EXPORT_DIR:-} ]]; then printf '%s\n' "$outbound_proxy_config_json" >"$TEST_VLESS_EXPORT_DIR/vless-none.json"; fi
    parse_proxy_uri vless "vless://$vless_uuid@[2001:db8::2]:443?security=none&packetEncoding=packetaddr#PacketAddress" || fail "VLESS packetaddr encoding should parse"
    [[ $(jq -r '.packet_encoding' <<<"$outbound_proxy_config_json") == packetaddr ]] || fail "packetaddr should map to the native packet_encoding field"
    if [[ ${TEST_VLESS_EXPORT_DIR:-} ]]; then printf '%s\n' "$outbound_proxy_config_json" >"$TEST_VLESS_EXPORT_DIR/vless-packetaddr.json"; fi
    parse_proxy_uri vless "vless://$vless_uuid@vless.example.com:443?security=tls&sni=front.example.com&serverName=front.example.com&alpn=h2%2Chttp%2F1.1&fp=firefox&fingerprint=firefox&allowInsecure=1&insecure=true&packet_encoding=xudp#TLS" || fail "VLESS TLS aliases and boolean aliases with equal meaning should parse"
    jq -e '.tls.enabled == true and .tls.server_name == "front.example.com" and .tls.alpn == ["h2","http/1.1"] and .tls.utls.enabled == true and .tls.utls.fingerprint == "firefox" and .tls.insecure == true and .packet_encoding == "xudp" and .flow == null' <<<"$outbound_proxy_config_json" >/dev/null || fail "VLESS TLS fields should use native JSON types and preserve ALPN order"
    if [[ ${TEST_VLESS_EXPORT_DIR:-} ]]; then printf '%s\n' "$outbound_proxy_config_json" >"$TEST_VLESS_EXPORT_DIR/vless-tls-insecure.json"; fi
    parse_proxy_uri vless "vless://$vless_uuid@vless.example.com:443?security=tls&flow=xtls-rprx-vision#TLSVision" || fail "VLESS Vision should be accepted with TCP + TLS"
    jq -e '.flow == "xtls-rprx-vision" and .tls.enabled == true' <<<"$outbound_proxy_config_json" >/dev/null || fail "VLESS TLS + Vision should retain flow and TLS fields"
    if [[ ${TEST_VLESS_EXPORT_DIR:-} ]]; then printf '%s\n' "$outbound_proxy_config_json" >"$TEST_VLESS_EXPORT_DIR/vless-tls-vision.json"; fi
    parse_proxy_uri vless "vless://$vless_uuid@vless.example.com:443?security=tls&sni=front.example.com&fp=none#TLSDefault" || fail "TLS default certificate validation should parse"
    jq -e '.tls.enabled == true and .tls.insecure == false and (.tls | has("utls") | not)' <<<"$outbound_proxy_config_json" >/dev/null || fail "TLS should validate certificates by default and fp=none should omit uTLS"
    if [[ ${TEST_VLESS_EXPORT_DIR:-} ]]; then printf '%s\n' "$outbound_proxy_config_json" >"$TEST_VLESS_EXPORT_DIR/vless-tls.json"; fi
    ech_base64=${TEST_ECH_BASE64:-AA==}
    ech_expected_body=$(printf '%s' "$ech_base64" | base64 -d 2>/dev/null | base64) || fail "ECH test fixture must be valid Base64"
    ech_expected_pem="-----BEGIN ECH CONFIGS-----"$'\n'"$ech_expected_body"$'\n'"-----END ECH CONFIGS-----"
    parse_proxy_uri vless "vless://$vless_uuid@ech.example.com:443?security=tls&ech=$ech_base64#ECH" || fail "static ECH Base64 should parse"
    jq -e --arg config "$ech_expected_pem" '.tls.ech.enabled == true and .tls.ech.config == $config' <<<"$outbound_proxy_config_json" >/dev/null || fail "bare ECH Base64 should normalize to ECH CONFIGS PEM"
    if [[ ${TEST_VLESS_EXPORT_DIR:-} ]]; then printf '%s\n' "$outbound_proxy_config_json" >"$TEST_VLESS_EXPORT_DIR/vless-ech.json"; fi

    ech_encoded=$(printf '%s' "$ech_expected_pem" | jq -sRr '@uri')
    parse_proxy_uri vless "vless://$vless_uuid@ech.example.com:443?security=tls&ech=$ech_encoded#ECH-Pem" || fail "URL-decoded ECH CONFIGS PEM should parse"
    jq -e --arg config "$ech_expected_pem" '.tls.ech.enabled == true and .tls.ech.config == $config' <<<"$outbound_proxy_config_json" >/dev/null || fail "ECH PEM query value should normalize to the native config string"
    ech_raw_uri=$(printf 'vless://%s@ech.example.com:443?security=tls&ech=%s#ECH-Raw' "$vless_uuid" "$ech_expected_pem")
    parse_proxy_uri vless "$ech_raw_uri" || fail "legal ECH PEM newlines should be allowed inside the ech field"
    jq -e --arg config "$ech_expected_pem" '.tls.ech.config == $config' <<<"$outbound_proxy_config_json" >/dev/null || fail "raw ECH PEM should preserve its config block"
    parse_proxy_uri vless "vless://$vless_uuid@ech.example.com:443?security=tls&ech=#ECH-DNS" || fail "explicit empty ech should enable DNS-based ECH"
    jq -e '.tls.ech.enabled == true and (.tls.ech | has("config") | not)' <<<"$outbound_proxy_config_json" >/dev/null || fail "empty ech should omit static config and use the native DNS behavior"
    if parse_proxy_uri vless "vless://$vless_uuid@ech.example.com:443?security=tls&fp=chrome&ech=$ech_base64"; then
        fail "ECH with uTLS fingerprint must be rejected when it cannot be faithfully combined"
    fi
    [[ $outbound_proxy_parse_error == *"ECH"* && $outbound_proxy_parse_error == *"fingerprint"* ]] || fail "ECH fingerprint incompatibility should be explained: $outbound_proxy_parse_error"
    if parse_proxy_uri vless "vless://$vless_uuid@ech.example.com:443?security=reality&pbk=$vless_pbk&ech=$ech_base64"; then
        fail "ECH with Reality must be rejected when it cannot be faithfully represented"
    fi
    [[ $outbound_proxy_parse_error == *"ECH"* ]] || fail "ECH security incompatibility should be explained: $outbound_proxy_parse_error"
    for bad_ech in \
        'example.com,AA==' \
        '-----BEGIN ECH KEYS-----%0AAA%3D%3D%0A-----END ECH KEYS-----' \
        '-----BEGIN ECH CONFIGS-----%0AAA%3D%3D%0ATRAILER%0A-----END ECH CONFIGS-----'; do
        if parse_proxy_uri vless "vless://$vless_uuid@ech.example.com:443?security=tls&ech=$bad_ech"; then
            fail "mixed or malformed ECH parameters must be rejected: $bad_ech"
        fi
    done
    if parse_proxy_uri vless "vless://$vless_uuid@ech.example.com:443?security=tls&sni=bad%0Aname&ech=$ech_base64"; then
        fail "ECH exception must not allow control characters in SNI"
    fi
    bad_name_uri=$(printf 'vless://%s@ech.example.com:443?security=tls&ech=%s#Bad\nName' "$vless_uuid" "$ech_base64")
    if parse_proxy_uri vless "$bad_name_uri"; then
        fail "ECH exception must not allow control characters in the display name"
    fi
    bad_authority_uri=$(printf 'vless://%s@ech.\nexample.com:443?security=tls&ech=%s' "$vless_uuid" "$ech_base64")
    if parse_proxy_uri vless "$bad_authority_uri"; then
        fail "ECH exception must not allow control characters in the authority"
    fi

    parse_proxy_uri vless "vless://$vless_uuid@vless.example.com:443?security=tls&sni=front.example.com&vcn=front.example.com" || fail "vcn equal to the actual SNI should be treated as equivalent"
    jq -e '.tls.server_name == "front.example.com" and (.tls | has("vcn") | not)' <<<"$outbound_proxy_config_json" >/dev/null || fail "equivalent vcn should not add an independent native certificate name"
    parse_proxy_uri vless "vless://$vless_uuid@vless.example.com:443?security=tls&vcn=vless.example.com" || fail "vcn equal to the default certificate name should be treated as equivalent"
    if parse_proxy_uri vless "vless://$vless_uuid@vless.example.com:443?security=tls&sni=front.example.com&vcn=other.example.com"; then
        fail "an independent vcn override must be rejected"
    fi
    [[ $outbound_proxy_parse_error == *"vcn"* ]] || fail "independent vcn rejection should identify the field: $outbound_proxy_parse_error"
    if parse_proxy_uri vless "vless://$vless_uuid@vless.example.com:443?security=tls&sni=front.example.com&vcn=front.example.com%2Cother.example.com"; then
        fail "multiple independent vcn values must be rejected"
    fi
    if parse_proxy_uri vless "vless://$vless_uuid@vless.example.com:443?security=none&vcn=vless.example.com"; then
        fail "vcn must not be accepted without TLS certificate validation"
    fi

    is_core_ver=1.15.0-alpha.13
    pin_zero_base64=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
    pin_text_hex=3031323334353637383961626364656630313233343536373839616263646566
    pin_text_base64=$(printf '%s' '0123456789abcdef0123456789abcdef' | base64 -w 0)
    parse_proxy_uri vless "vless://$vless_uuid@vless.example.com:443?security=tls&pcs=$pin_zero_base64,$pin_text_hex#Pins" || fail "valid whole-certificate SHA-256 pins should parse on a capable core version"
    jq -e --arg first "$pin_zero_base64" --arg second "$pin_text_base64" '.tls.certificate_sha256 == [$first,$second]' <<<"$outbound_proxy_config_json" >/dev/null || fail "pcs must retain multiple 32-byte whole-certificate pins as normalized Base64 values"
    if [[ ${TEST_VLESS_EXPORT_DIR:-} ]]; then printf '%s\n' "$outbound_proxy_config_json" >"$TEST_VLESS_EXPORT_DIR/vless-pcs.json"; fi
    is_core_ver=1.14.0
    if parse_proxy_uri vless "vless://$vless_uuid@vless.example.com:443?security=tls&pcs=$pin_zero_base64"; then
        fail "sing-box 1.14.0 must reject non-empty whole-certificate pcs"
    fi
    [[ $outbound_proxy_parse_error == *"pcs"* && $outbound_proxy_parse_error == *"1.14.0"* ]] || fail "v1.14.0 pcs rejection should name the unsupported feature and version: $outbound_proxy_parse_error"
    is_core_ver=1.15.0-alpha.13
    if parse_proxy_uri vless "vless://$vless_uuid@vless.example.com:443?security=none&pcs=$pin_zero_base64"; then
        fail "certificate pins must require TLS"
    fi
    [[ $outbound_proxy_parse_error == *"pcs"* ]] || fail "pcs without TLS should identify the field: $outbound_proxy_parse_error"
    for bad_pcs in 'AA==' 'zz' "$pin_zero_base64,"; do
        if parse_proxy_uri vless "vless://$vless_uuid@vless.example.com:443?security=tls&pcs=$bad_pcs"; then
            fail "invalid or partial pcs digest should be rejected: $bad_pcs"
        fi
    done
    parse_proxy_uri vless "vless://$vless_uuid@vless.example.com:443?security=tls&pcs=" || fail "an explicit empty pcs value should not enable pinning"
    jq -e '(.tls | has("certificate_sha256") | not)' <<<"$outbound_proxy_config_json" >/dev/null || fail "empty pcs should omit the whole-certificate pin list"

    parse_proxy_uri vless "vless://$vless_uuid@vless.example.com:443?security=tls&spx=&spiderX=" || fail "empty Reality spiderX values should remain disabled"
    for bad_param in \
        'spx=%2Fpath' \
        'spiderX=%2Fpath' \
        'type=xhttp' \
        'extra=opaque' \
        'type=kcp' \
        'fm=mask' \
        'mode=auto' \
        'encryption=aes-128-gcm' \
        'mux=4' \
        'smux=1'; do
        if parse_proxy_uri vless "vless://$vless_uuid@vless.example.com:443?$bad_param"; then
            fail "unmapped VLESS extension must be rejected: $bad_param"
        fi
        bad_key=${bad_param%%=*}
        [[ $outbound_proxy_parse_error == *"$bad_key"* || $bad_key == type && $outbound_proxy_parse_error == *"type=xhttp"* ]] || fail "unmapped VLESS extension should identify its field: $bad_param ($outbound_proxy_parse_error)"
    done
    parse_proxy_uri vless "vless://$vless_uuid@reality.example.com:443?security=reality&flow=xtls-rprx-vision&publicKey=$vless_pbk&pbk=$vless_pbk&sid=&shortId=&skip-cert-verify=1&insecure=true#Reality" || fail "VLESS Reality aliases, empty short ID, and Vision should parse"
    jq -e '.flow == "xtls-rprx-vision" and .tls.enabled == true and .tls.server_name == "reality.example.com" and .tls.utls.enabled == true and .tls.utls.fingerprint == "chrome" and .tls.insecure == true and .tls.reality.enabled == true and .tls.reality.public_key == "'"$vless_pbk"'" and .tls.reality.short_id == ""' <<<"$outbound_proxy_config_json" >/dev/null || fail "VLESS Reality should retain the public-key authentication and default short ID"
    if [[ ${TEST_VLESS_EXPORT_DIR:-} ]]; then printf '%s\n' "$outbound_proxy_config_json" >"$TEST_VLESS_EXPORT_DIR/vless-reality-vision.json"; fi

    parse_proxy_uri vless "vless://$vless_uuid@ws.example.com:443?type=ws&security=none&path=%2Fsocket%3Ftoken%3Da%2526b#WS" || fail "VLESS WS without TLS should parse"
    jq -e '.transport.type == "ws" and .transport.path == "/socket?token=a%26b" and (.transport.headers | not) and (.tls | not)' <<<"$outbound_proxy_config_json" >/dev/null || fail "WS should preserve encoded path query semantics without forcing TLS or Host"
    if [[ ${TEST_VLESS_EXPORT_DIR:-} ]]; then printf '%s\n' "$outbound_proxy_config_json" >"$TEST_VLESS_EXPORT_DIR/vless-ws-none.json"; fi
    parse_proxy_uri vless "vless://$vless_uuid@ws.example.com:443?type=ws&security=tls&sni=tls.example.com&host=ws.example.com&path=%2Fws%3Fed%3D16%26eh%3Dx-early-data%26token%3Da%2526b" || fail "VLESS WS TLS and early data in path should parse"
    jq -e '.transport.type == "ws" and .transport.path == "/ws?token=a%26b" and .transport.headers.Host == "ws.example.com" and .transport.max_early_data == 16 and .transport.early_data_header_name == "x-early-data" and .tls.server_name == "tls.example.com"' <<<"$outbound_proxy_config_json" >/dev/null || fail "WS should consume only inner early-data parameters and keep Host distinct from SNI"
    if [[ ${TEST_VLESS_EXPORT_DIR:-} ]]; then printf '%s\n' "$outbound_proxy_config_json" >"$TEST_VLESS_EXPORT_DIR/vless-ws-tls.json"; fi
    parse_proxy_uri vless "vless://$vless_uuid@ws.example.com:443?type=ws&security=tls&ed=8&eh=Custom-Early" || fail "VLESS WS outer early data should parse"
    jq -e '.transport.path == "/" and .transport.max_early_data == 8 and .transport.early_data_header_name == "Custom-Early"' <<<"$outbound_proxy_config_json" >/dev/null || fail "WS should use the default path and preserve an explicit early-data header"
    parse_proxy_uri vless "vless://$vless_uuid@ws.example.com:443?type=ws&security=none&ed=0" || fail "VLESS WS should accept zero early-data size"
    jq -e '.transport.max_early_data == 0 and (.transport | has("early_data_header_name") | not)' <<<"$outbound_proxy_config_json" >/dev/null || fail "zero WS early data should not add a header name"
    parse_proxy_uri vless "vless://$vless_uuid@ws.example.com:443?type=ws&security=tls&path=%2Fws%3Fed%3D12&ed=12" || fail "equal outer and inner WS early-data values should coalesce"
    jq -e '.transport.path == "/ws" and .transport.max_early_data == 12 and .transport.early_data_header_name == "Sec-WebSocket-Protocol"' <<<"$outbound_proxy_config_json" >/dev/null || fail "WS should remove consumed inner early-data parameters and use the default header"
    parse_proxy_uri vless "vless://$vless_uuid@ws.example.com:443?type=ws&security=reality&pbk=$vless_pbk" || fail "VLESS WS Reality should parse without imposing a Vision flow"
    if [[ ${TEST_VLESS_EXPORT_DIR:-} ]]; then printf '%s\n' "$outbound_proxy_config_json" >"$TEST_VLESS_EXPORT_DIR/vless-ws-reality.json"; fi

    parse_proxy_uri vless "vless://$vless_uuid@grpc.example.com:443?type=grpc&security=none&serviceName=svc&service_name=svc&mode=gun" || fail "VLESS gRPC without TLS and equal service-name aliases should parse"
    jq -e '.transport.type == "grpc" and .transport.service_name == "svc" and (.transport | has("mode") | not) and (.tls | not)' <<<"$outbound_proxy_config_json" >/dev/null || fail "gRPC should map serviceName, omit its default mode, and remain unencrypted"
    if [[ ${TEST_VLESS_EXPORT_DIR:-} ]]; then printf '%s\n' "$outbound_proxy_config_json" >"$TEST_VLESS_EXPORT_DIR/vless-grpc-none.json"; fi
    parse_proxy_uri vless "vless://$vless_uuid@grpc.example.com:443?type=grpc&security=tls&sni=tls.example.com&service_name=" || fail "VLESS gRPC should preserve an explicitly empty service name"
    jq -e '.transport.type == "grpc" and .transport.service_name == "" and .tls.server_name == "tls.example.com"' <<<"$outbound_proxy_config_json" >/dev/null || fail "gRPC explicit empty serviceName must remain distinct from omission and SNI"
    parse_proxy_uri vless "vless://$vless_uuid@grpc.example.com:443?type=grpc&security=tls&sni=grpc-tls.example.com&serviceName=svc%2Ftls" || fail "VLESS gRPC TLS serviceName should parse"
    jq -e '.transport.type == "grpc" and .transport.service_name == "svc/tls" and .tls.server_name == "grpc-tls.example.com"' <<<"$outbound_proxy_config_json" >/dev/null || fail "gRPC TLS should map the serviceName alias separately from SNI"
    if [[ ${TEST_VLESS_EXPORT_DIR:-} ]]; then printf '%s\n' "$outbound_proxy_config_json" >"$TEST_VLESS_EXPORT_DIR/vless-grpc-tls.json"; fi
    parse_proxy_uri vless "vless://$vless_uuid@grpc.example.com:443?type=grpc&security=reality&pbk=$vless_pbk&serviceName=svc" || fail "VLESS gRPC Reality should parse without imposing a Vision flow"
    if [[ ${TEST_VLESS_EXPORT_DIR:-} ]]; then printf '%s\n' "$outbound_proxy_config_json" >"$TEST_VLESS_EXPORT_DIR/vless-grpc-reality.json"; fi

    export FAKE_CORE_TAGS=with_gvisor,with_quic,with_utls
    parse_proxy_uri vless "vless://$vless_uuid@grpc.example.com:443?type=grpc&security=tls&sni=front.example.com&authority=front.example.com:443" || fail "lite gRPC authority matching its default should be accepted"
    if parse_proxy_uri vless "vless://$vless_uuid@grpc.example.com:443?type=grpc&security=tls&sni=front.example.com&authority=front.example.com"; then fail "lite gRPC authority must include the default port"; fi
    parse_proxy_uri vless "vless://$vless_uuid@[2001:db8::2]:443?type=grpc&authority=%5B2001%3Adb8%3A%3A2%5D%3A443" || fail "lite gRPC IPv6 authority should use brackets"
    export FAKE_CORE_TAGS=with_grpc,with_gvisor,with_utls
    parse_proxy_uri vless "vless://$vless_uuid@grpc.example.com:443?type=grpc&security=tls&sni=front.example.com&authority=front.example.com" || fail "full gRPC authority matching its TLS default should be accepted"
    if parse_proxy_uri vless "vless://$vless_uuid@grpc.example.com:443?type=grpc&security=tls&sni=front.example.com&authority=front.example.com:443"; then fail "full gRPC authority must not include the port when TLS supplies the name"; fi
    export FAKE_CORE_VERSION=1.15.0
    if parse_proxy_uri vless "vless://$vless_uuid@grpc.example.com:443?type=grpc&authority=grpc.example.com:443"; then fail "unknown gRPC authority build must be rejected"; fi
    export FAKE_CORE_VERSION=1.14.0 FAKE_CORE_TAGS=with_gvisor,with_quic,with_utls
    parse_proxy_uri vless "vless://$vless_uuid@grpc.example.com:443?type=grpc&authority=" || fail "an empty gRPC authority should not require build detection"
    if parse_proxy_uri vless "vless://$vless_uuid@grpc.example.com:443?type=grpc&unknown=1"; then fail "unknown VLESS transport parameters must be rejected"; fi
    [[ $outbound_proxy_parse_error == *"unknown"* ]] || fail "unknown VLESS transport rejection should identify the parameter: $outbound_proxy_parse_error"

    for bad_uri in \
        "vless://not-a-uuid@vless.example.com:443" \
        "vless://$vless_uuid@vless.example.com:443?encryption=aes-128-gcm" \
        "vless://$vless_uuid@vless.example.com:443?type=ws&security=tls&flow=xtls-rprx-vision" \
        "vless://$vless_uuid@vless.example.com:443?security=none&sni=front.example.com" \
        "vless://$vless_uuid@vless.example.com:443?security=none&flow=xtls-rprx-vision" \
        "vless://$vless_uuid@vless.example.com:443?security=reality" \
        "vless://$vless_uuid@vless.example.com:443?security=reality&pbk=invalid" \
        "vless://$vless_uuid@vless.example.com:443?security=reality&pbk=$vless_pbk&sid=abc" \
        "vless://$vless_uuid@vless.example.com:443?security=reality&pbk=$vless_pbk&sid=0123456789abcdef0" \
        "vless://$vless_uuid:password@vless.example.com:443" \
        "vless://$vless_uuid@vless.example.com:0" \
        "vless://$vless_uuid@vless.example.com:65536" \
        "https://$vless_uuid@vless.example.com:443" \
        "vless://$vless_uuid@vless.example.com:443#Bad%" \
        "vless://$vless_uuid@vless.example.com:443?security=tls&fp=unknown" \
        "vless://$vless_uuid@vless.example.com:443?security=tls&allowInsecure=yes" \
        "vless://$vless_uuid@vless.example.com:443?security=tls&packetEncoding=other" \
        "vless://$vless_uuid@vless.example.com:443?security=tls&sni=a&serverName=b" \
        "vless://$vless_uuid@vless.example.com:443?security=tls&sni=a&sni=b" \
        "vless://$vless_uuid@vless.example.com:443?security=tls&allowInsecure=0&insecure=true" \
        "vless://$vless_uuid@vless.example.com:443?security=tls&path=%2Fws" \
        "vless://$vless_uuid@vless.example.com:443?type=ws&path=" \
        "vless://$vless_uuid@vless.example.com:443?type=ws&host=" \
        "vless://$vless_uuid@vless.example.com:443?type=ws&host=ws.example.com%2Cother.example.com" \
        "vless://$vless_uuid@vless.example.com:443?type=grpc&mode=multi" \
        "vless://$vless_uuid@vless.example.com:443?type=http&security=tls&ed=16" \
        "vless://$vless_uuid@vless.example.com:443?type=quic&security=tls&serviceName=ignored" \
        "vless://$vless_uuid@vless.example.com:443?type=quic&security=tls&authority=ignored" \
        "vless://$vless_uuid@vless.example.com:443?type=grpc&mode=guna" \
        "vless://$vless_uuid@vless.example.com:443?type=grpc&mode=unknown" \
        "vless://$vless_uuid@vless.example.com:443?type=grpc&ed=4" \
        "vless://$vless_uuid@vless.example.com:443?type=ws&authority=ws.example.com" \
        "vless://$vless_uuid@vless.example.com:443?type=grpc&serviceName=a&service_name=b" \
        "vless://$vless_uuid@vless.example.com:443?type=grpc&authority=wrong.example.com:443" \
        "vless://$vless_uuid@vless.example.com:443?type=grpc&security=tls&flow=xtls-rprx-vision" \
        "vless://$vless_uuid@vless.example.com:443?type=ws&path=%2Fws%3Fed%3D1&ed=2" \
        "vless://$vless_uuid@vless.example.com:443?type=ws&ed=2&eh=Outer&path=%2Fws%3Feh%3DInner" \
        "vless://$vless_uuid@vless.example.com:443?type=ws&eh=Header" \
        "vless://$vless_uuid@vless.example.com:443?type=ws&ed=not-a-number" \
        "vless://$vless_uuid@vless.example.com:443?type=ws&ed=4294967296" \
        "vless://$vless_uuid@vless.example.com:443?type=ws&ed=0&eh=Header" \
        "vless://$vless_uuid@vless.example.com:443?type=ws&path=%2Fws%3Fed%3D1%26ed%3D2" \
        "vless://$vless_uuid@vless.example.com:443?type=ws&headerType=http" \
        "vless://$vless_uuid@vless.example.com:443?type=grpc&path=%2Fgrpc" \
        "vless://$vless_uuid@vless.example.com:443?type=ws&serviceName=svc" \
        "vless://$vless_uuid@vless.example.com:443?type=tcp&host=ws.example.com" \
        "vless://$vless_uuid@vless.example.com:443?security=tls&sni=%00bad"; do
        if parse_proxy_uri vless "$bad_uri"; then
            fail "unsupported or invalid VLESS URI should be rejected: $bad_uri"
        fi
    done
    vless_uri="vless://$vless_uuid@reality.example.com:443?type=raw&security=reality&flow=xtls-rprx-vision&pbk=$vless_pbk&sid=01020304&skip-cert-verify=1#VLESS%20%E8%8A%82%E7%82%B9"
    if change_output=$(printf '6\n%s\n' "$vless_uri" | change node-one.json outbound 2>&1); then :; else fail "VLESS Reality menu entry should apply: $change_output"; fi
    [[ $change_output == *"配置已应用"* && $change_output == *"VLESS 节点"* ]] || fail "VLESS menu success should show the applied upstream name: $change_output"
    [[ $change_output != *"$vless_uuid"* && $change_output != *"$vless_pbk"* && $change_output != *"vless://"* ]] || fail "VLESS menu output must not expose credentials or the share link"
    jq -e '.outbound_mode == "VLESS 出站" and .outbound_proxy.name == "VLESS 节点" and .outbound_proxy.config.type == "vless" and .outbound_proxy.config.uuid == "'"$vless_uuid"'" and .outbound_proxy.config.tls.reality.public_key == "'"$vless_pbk"'"' "$meta_file" >/dev/null || fail "VLESS normalized config should be saved in the shared per-node proxy cache"
    jq -e '.outbounds[] | select(.tag | startswith("managed_node_vless_")) | .type == "vless" and .flow == "xtls-rprx-vision" and .tls.reality.public_key == "'"$vless_pbk"'" and (has("network") | not) and (has("transport") | not)' "$is_config_json" >/dev/null || fail "runtime VLESS outbound should carry native Reality/Vision fields without restricting proxied traffic to TCP"
    [[ $(current_outbound_mode_display node-one.json) == 'VLESS 代理出站 (VLESS 节点)，跳过 TLS 证书校验' ]] || fail "VLESS renderer should display the upstream name and skipped certificate verification"
    cp "$meta_file" "$case_dir/meta.before"
    cp "$is_config_json" "$case_dir/config.before"
    restart_before=$(restart_count)
    for invalid_vless_uri in \
        "vless://$vless_uuid@vless.example.com:443?type=xhttp&security=tls" \
        "vless://$vless_uuid@vless.example.com:443?type=ws&path="; do
        if change_output=$(printf '6\n%s\n' "$invalid_vless_uri" | change node-one.json outbound 2>&1); then
            fail "invalid VLESS replacement should fail: $invalid_vless_uri"
        fi
        [[ $change_output == *"VLESS"* ]] || fail "invalid VLESS input should name the rejected capability: $change_output"
        if [[ $invalid_vless_uri == *"type=xhttp"* ]]; then
            [[ $change_output == *"xhttp"* ]] || fail "unsupported VLESS transport should name its type: $change_output"
        else
            [[ $change_output == *"path"* ]] || fail "empty VLESS WebSocket path should name the rejected field: $change_output"
        fi
        cmp -s "$case_dir/meta.before" "$meta_file" || fail "invalid VLESS replacement must preserve metadata"
        cmp -s "$case_dir/config.before" "$is_config_json" || fail "invalid VLESS replacement must preserve the public config"
        [[ $(restart_count) == "$restart_before" ]] || fail "invalid VLESS replacement must not restart the service"
    done

    ws_uri="vless://$vless_uuid@ws.example.com:443?type=ws&security=tls&sni=tls.example.com&host=ws.example.com&path=%2Fsocket%3Ftoken%3Da%2526b%26ed%3D16#WS-Upstream"
    change_output=$(printf '6\n%s\n' "$ws_uri" | change node-one.json outbound 2>&1) || fail "VLESS WS menu entry should apply: $change_output"
    [[ $change_output == *"配置已应用"* && $change_output == *"WS-Upstream"* ]] || fail "VLESS WS success should show the upstream name: $change_output"
    [[ $change_output != *"$vless_uuid"* && $change_output != *"vless://"* ]] || fail "VLESS WS output must not expose credentials or the share link"
    jq -e '.outbound_mode == "VLESS 出站" and .outbound_proxy.name == "WS-Upstream" and .outbound_proxy.config.transport.type == "ws" and .outbound_proxy.config.transport.path == "/socket?token=a%26b" and .outbound_proxy.config.transport.max_early_data == 16' "$meta_file" >/dev/null || fail "VLESS WS normalized config should be cached"
    jq -e '.outbounds[] | select(.tag | startswith("managed_node_vless_")) | .transport.type == "ws" and .transport.path == "/socket?token=a%26b" and .tls.server_name == "tls.example.com" and .transport.headers.Host == "ws.example.com"' "$is_config_json" >/dev/null || fail "runtime VLESS WS outbound should preserve the normalized transport and TLS fields"
    [[ $(current_outbound_mode_display node-one.json) == 'VLESS 代理出站 (WS-Upstream)，校验 TLS 证书' ]] || fail "VLESS WS renderer should display the upstream name and default certificate verification"
    change_output=$(printf '3\n' | change node-one.json outbound 2>&1) || fail "switching cached WS VLESS to direct should succeed: $change_output"
    jq -e '.outbound_mode == "仅V4" and .outbound_proxy.config.transport.type == "ws"' "$meta_file" >/dev/null || fail "switching direct should retain the WS VLESS cache"
    change_output=$(printf '6\n\n' | change node-one.json outbound 2>&1) || fail "cached WS VLESS config should be reusable: $change_output"
    jq -e '.outbounds[] | select(.tag | startswith("managed_node_vless_")) | .transport.type == "ws" and .transport.max_early_data == 16' "$is_config_json" >/dev/null || fail "reusing WS cache should restore the normalized transport"

    grpc_uri="vless://$vless_uuid@grpc.example.com:443?type=grpc&security=tls&sni=grpc-tls.example.com&serviceName=api%2Fv1#GRPC-Upstream"
    change_output=$(printf '6\n%s\n' "$grpc_uri" | change node-one.json outbound 2>&1) || fail "VLESS gRPC menu entry should apply: $change_output"
    [[ $change_output == *"配置已应用"* && $change_output == *"GRPC-Upstream"* ]] || fail "VLESS gRPC success should show the upstream name: $change_output"
    [[ $change_output != *"$vless_uuid"* && $change_output != *"vless://"* ]] || fail "VLESS gRPC output must not expose credentials or the share link"
    jq -e '.outbound_mode == "VLESS 出站" and .outbound_proxy.name == "GRPC-Upstream" and .outbound_proxy.config.transport.type == "grpc" and .outbound_proxy.config.transport.service_name == "api/v1"' "$meta_file" >/dev/null || fail "VLESS gRPC normalized config should be cached"
    jq -e '.outbounds[] | select(.tag | startswith("managed_node_vless_")) | .transport.type == "grpc" and .transport.service_name == "api/v1" and .tls.server_name == "grpc-tls.example.com"' "$is_config_json" >/dev/null || fail "runtime VLESS gRPC outbound should preserve serviceName and separate TLS SNI"
    [[ $(current_outbound_mode_display node-one.json) == 'VLESS 代理出站 (GRPC-Upstream)，校验 TLS 证书' ]] || fail "VLESS gRPC renderer should display the upstream name and default certificate verification"
    cp "$meta_file" "$case_dir/meta.before"
    cp "$is_config_json" "$case_dir/config.before"
    restart_before=$(restart_count)
    for bad_grpc_uri in \
        "vless://$vless_uuid@grpc.example.com:443?type=grpc&mode=multi" \
        "vless://$vless_uuid@grpc.example.com:443?type=grpc&authority=other.example.com:443"; do
        if change_output=$(printf '6\n%s\n' "$bad_grpc_uri" | change node-one.json outbound 2>&1); then
            fail "invalid VLESS gRPC parameters should fail without replacing the cached outbound"
        fi
        cmp -s "$case_dir/meta.before" "$meta_file" || fail "invalid VLESS gRPC parameters must preserve metadata"
        cmp -s "$case_dir/config.before" "$is_config_json" || fail "invalid VLESS gRPC parameters must preserve runtime config"
        [[ $(restart_count) == "$restart_before" ]] || fail "invalid VLESS gRPC parameters must not restart the service"
    done
    export TEST_REJECT_GRPC_CHECK=1
    if change_output=$(printf '6\n%s\n' "$grpc_uri" | change node-one.json outbound 2>&1); then
        fail "a kernel check that lacks gRPC capability must fail the menu operation"
    fi
    unset TEST_REJECT_GRPC_CHECK
    [[ $change_output == *"完整配置校验失败"* ]] || fail "missing gRPC capability should report complete config validation failure: $change_output"
    cmp -s "$case_dir/meta.before" "$meta_file" || fail "missing gRPC capability must preserve metadata"
    cmp -s "$case_dir/config.before" "$is_config_json" || fail "missing gRPC capability must preserve runtime config"
    [[ $(restart_count) == "$restart_before" ]] || fail "missing gRPC capability must not restart the service"

    change_output=$(printf '6\n\n' | change node-one.json outbound 2>&1) || fail "cached VLESS config should be reusable: $change_output"
    change_output=$(printf '3\n' | change node-one.json outbound 2>&1) || fail "switching VLESS to direct should succeed: $change_output"
    jq -e '.outbound_mode == "仅V4" and .outbound_proxy.config.type == "vless"' "$meta_file" >/dev/null || fail "switching to direct should retain the VLESS cache"
    jq -e '[.outbounds[] | select(.tag | startswith("managed_node_vless_"))] | length == 0' "$is_config_json" >/dev/null || fail "switching to direct should remove the active VLESS outbound"
    change_output=$(printf '6\n\n' | change node-one.json outbound 2>&1) || fail "VLESS cache should remain reusable after switching direct: $change_output"
    ss_auth=$(printf '%s' 'aes-128-gcm:secret' | base64 | tr -d '\n')
    ss_uri="ss://${ss_auth}@127.0.0.1:8388#SS-Replacement"
    change_output=$(printf '5\n%s\n' "$ss_uri" | change node-one.json outbound 2>&1) || fail "VLESS to SS replacement should succeed: $change_output"
    jq -e '.outbound_mode == "SS 出站" and .outbound_proxy.config.type == "shadowsocks"' "$meta_file" >/dev/null || fail "SS replacement should replace the VLESS cache"
    change_output=$(printf '6\n%s\n' "$vless_uri" | change node-one.json outbound 2>&1) || fail "SS to VLESS replacement should succeed: $change_output"
    jq -e '.outbound_mode == "VLESS 出站" and .outbound_proxy.config.type == "vless"' "$meta_file" >/dev/null || fail "VLESS replacement should replace the SS cache"
    change_output=$(printf '6\n\n' | change node-one.json mode 2>&1) || fail "non-Snell mode compatibility entry should reuse VLESS: $change_output"

    ech_menu_uri="vless://$vless_uuid@ech.example.com:443?security=tls&ech=$ech_encoded#ECH+Menu"
    change_output=$(printf '6\n%s\n' "$ech_menu_uri" | change node-one.json outbound 2>&1) || fail "VLESS ECH import should apply: $change_output"
    [[ $change_output == *"配置已应用"* && $change_output == *"ECH+Menu"* ]] || fail "ECH success should display the name and applied state: $change_output"
    [[ $change_output != *"$ech_base64"* && $change_output != *"vless://"* ]] || fail "ECH import should not echo the full link or config"
    jq -e --arg config "$ech_expected_pem" '.outbound_proxy.config.tls.ech.enabled == true and .outbound_proxy.config.tls.ech.config == $config' "$meta_file" >/dev/null || fail "ECH normalized config should be cached"
    jq -e --arg config "$ech_expected_pem" '.outbounds[] | select(.tag == "managed_node_vless_node-one_json") | .tls.ech.enabled == true and .tls.ech.config == $config' "$is_config_json" >/dev/null || fail "ECH config should reach the runtime outbound"

    vcn_menu_uri="vless://$vless_uuid@vless.example.com:443?security=tls&vcn=vless.example.com#VCN"
    change_output=$(printf '6\n%s\n' "$vcn_menu_uri" | change node-one.json outbound 2>&1) || fail "equivalent VLESS vcn should apply: $change_output"
    jq -e '.outbound_proxy.config.tls.server_name == "vless.example.com" and (.outbound_proxy.config.tls | has("vcn") | not)' "$meta_file" >/dev/null || fail "equivalent vcn should use the native server_name only"
    cp "$meta_file" "$case_dir/meta.before"
    cp "$is_config_json" "$case_dir/config.before"
    restart_before=$(restart_count)
    bad_vcn_uri="vless://$vless_uuid@vless.example.com:443?security=tls&sni=front.example.com&vcn=other.example.com#BadVCN"
    if change_output=$(printf '6\n%s\n' "$bad_vcn_uri" | change node-one.json outbound 2>&1); then
        fail "an independent VLESS vcn override must not apply"
    fi
    [[ $change_output == *"vcn"* ]] || fail "independent vcn should be explained: $change_output"
    cmp -s "$case_dir/meta.before" "$meta_file" || fail "independent vcn rejection must preserve metadata"
    cmp -s "$case_dir/config.before" "$is_config_json" || fail "independent vcn rejection must preserve runtime config"
    [[ $(restart_count) == "$restart_before" ]] || fail "independent vcn rejection must not restart the service"

    is_core_ver=1.14.0
    pcs_menu_uri="vless://$vless_uuid@vless.example.com:443?security=tls&pcs=$pin_zero_base64,$pin_text_hex#Pins"
    cp "$meta_file" "$case_dir/meta.before"
    cp "$is_config_json" "$case_dir/config.before"
    restart_before=$(restart_count)
    if change_output=$(printf '6\n%s\n' "$pcs_menu_uri" | change node-one.json outbound 2>&1); then
        fail "sing-box 1.14.0 must reject non-empty whole-certificate pcs"
    fi
    [[ $change_output == *"pcs"* && $change_output == *"1.14.0"* ]] || fail "v1.14.0 pcs rejection should name the feature and version: $change_output"
    cmp -s "$case_dir/meta.before" "$meta_file" || fail "v1.14.0 pcs rejection must preserve metadata"
    cmp -s "$case_dir/config.before" "$is_config_json" || fail "v1.14.0 pcs rejection must preserve runtime config"
    [[ $(restart_count) == "$restart_before" ]] || fail "v1.14.0 pcs rejection must not restart the service"

    is_core_ver=1.15.0-alpha.13
    change_output=$(printf '6\n%s\n' "$pcs_menu_uri" | change node-one.json outbound 2>&1) || fail "VLESS pcs should apply when the target version supports whole-certificate pins: $change_output"
    jq -e --arg first "$pin_zero_base64" --arg second "$pin_text_base64" '.outbound_proxy.config.tls.certificate_sha256 == [$first,$second]' "$meta_file" >/dev/null || fail "whole-certificate pins should be cached as a Base64 list"
    jq -e --arg first "$pin_zero_base64" --arg second "$pin_text_base64" '.outbounds[] | select(.tag == "managed_node_vless_node-one_json") | .tls.certificate_sha256 == [$first,$second]' "$is_config_json" >/dev/null || fail "whole-certificate pins should reach the runtime outbound"
    is_core_ver=1.14.0
    exit 0
    ;;
vless-http-quic)
    vless_uuid=550e8400-e29b-41d4-a716-446655440000
    vless_pbk=$(printf '%s' '01234567890123456789012345678901' | base64 | tr '+/' '-_' | tr -d '=\n')
    [[ ${TEST_VLESS_PUBLIC_KEY:-} ]] && vless_pbk=$TEST_VLESS_PUBLIC_KEY

    parse_proxy_uri vless "vless://$vless_uuid@http.example.com:443?type=http&path=%2Fapi%3Fv%3D1%26x%3D2&host=a.example.com%2Cb.example.com%2C%E4%BE%8B%E5%AD%90.com" || fail "HTTP transport should accept encoded path and host list"
    jq -e '.transport == {type:"http",path:"/api?v=1&x=2",host:["a.example.com","b.example.com","例子.com"]} and (.tls | not)' <<<"$outbound_proxy_config_json" >/dev/null || fail "HTTP should split its native host list and decode the path once"
    parse_proxy_uri vless "vless://$vless_uuid@http.example.com:443?type=http&host=one.example.com" || fail "HTTP without path should use its native default path"
    jq -e '.transport.path == "/" and .transport.host == ["one.example.com"]' <<<"$outbound_proxy_config_json" >/dev/null || fail "HTTP defaults and one-item host lists should remain explicit"
    parse_proxy_uri vless "vless://$vless_uuid@http.example.com:443?type=http&path=%2Fnative-lab&host=localhost" || fail "plain HTTP fixture should parse"
    if [[ ${TEST_VLESS_EXPORT_DIR:-} ]]; then printf '%s\n' "$outbound_proxy_config_json" >"$TEST_VLESS_EXPORT_DIR/http-none.json"; fi
    parse_proxy_uri vless "vless://$vless_uuid@http.example.com:443?type=h2&security=tls&path=%2Fnative-lab&host=localhost" || fail "h2 with TLS should map to native HTTP"
    jq -e '.transport == {type:"http",path:"/native-lab",host:["localhost"]} and .tls.enabled == true' <<<"$outbound_proxy_config_json" >/dev/null || fail "h2 should normalize to native HTTP without losing TLS"
    if [[ ${TEST_VLESS_EXPORT_DIR:-} ]]; then printf '%s\n' "$outbound_proxy_config_json" >"$TEST_VLESS_EXPORT_DIR/h2-tls.json"; fi
    parse_proxy_uri vless "vless://$vless_uuid@http.example.com:443?type=http&security=tls&allowInsecure=1&path=%2Fnative-lab&host=localhost" || fail "HTTP TLS fixture should parse"
    if [[ ${TEST_VLESS_EXPORT_DIR:-} ]]; then printf '%s\n' "$outbound_proxy_config_json" >"$TEST_VLESS_EXPORT_DIR/http-tls.json"; fi
    if parse_proxy_uri vless "vless://$vless_uuid@http.example.com:443?type=h2"; then
        fail "h2 without TLS or Reality must be rejected"
    fi
    parse_proxy_uri vless "vless://$vless_uuid@http.example.com:443?type=h2&security=reality&pbk=$vless_pbk&sni=localhost&path=%2Fnative-lab&host=localhost" || fail "h2 with Reality should use the native HTTP transport"
    jq -e '.transport.type == "http" and .tls.reality.enabled == true' <<<"$outbound_proxy_config_json" >/dev/null || fail "h2 with Reality should preserve the security fields"
    if [[ ${TEST_VLESS_EXPORT_DIR:-} ]]; then printf '%s\n' "$outbound_proxy_config_json" >"$TEST_VLESS_EXPORT_DIR/h2-reality.json"; fi
    parse_proxy_uri vless "vless://$vless_uuid@http.example.com:443?type=http&security=reality&pbk=$vless_pbk&sni=localhost&path=%2Fnative-lab&host=localhost" || fail "HTTP with Reality should retain the supported security combination"
    if [[ ${TEST_VLESS_EXPORT_DIR:-} ]]; then printf '%s\n' "$outbound_proxy_config_json" >"$TEST_VLESS_EXPORT_DIR/http-reality.json"; fi

    parse_proxy_uri vless "vless://$vless_uuid@upgrade.example.com:443?type=httpupgrade&security=tls&path=%2Fupgrade&host=upgrade.example.com" || fail "HTTPUpgrade with TLS should parse"
    jq -e '.transport == {type:"httpupgrade",path:"/upgrade",host:"upgrade.example.com"} and .tls.enabled == true' <<<"$outbound_proxy_config_json" >/dev/null || fail "HTTPUpgrade should keep host as one native string"
    parse_proxy_uri vless "vless://$vless_uuid@upgrade.example.com:443?type=httpupgrade&path=%2Fnative-lab&host=localhost" || fail "plain HTTPUpgrade fixture should parse"
    if [[ ${TEST_VLESS_EXPORT_DIR:-} ]]; then printf '%s\n' "$outbound_proxy_config_json" >"$TEST_VLESS_EXPORT_DIR/httpupgrade-none.json"; fi
    parse_proxy_uri vless "vless://$vless_uuid@upgrade.example.com:443?type=httpupgrade&security=tls&allowInsecure=1&path=%2Fnative-lab&host=localhost" || fail "HTTPUpgrade TLS fixture should parse"
    if [[ ${TEST_VLESS_EXPORT_DIR:-} ]]; then printf '%s\n' "$outbound_proxy_config_json" >"$TEST_VLESS_EXPORT_DIR/httpupgrade-tls.json"; fi
    parse_proxy_uri vless "vless://$vless_uuid@upgrade.example.com:443?type=httpupgrade&host=localhost" || fail "HTTPUpgrade without path should use its native default"
    jq -e '.transport.path == "/" and .transport.host == "localhost" and (.tls | not)' <<<"$outbound_proxy_config_json" >/dev/null || fail "HTTPUpgrade defaults should keep the host as one string"
    if parse_proxy_uri vless "vless://$vless_uuid@upgrade.example.com:443?type=httpupgrade&host=one.example.com%2Ctwo.example.com"; then
        fail "HTTPUpgrade must reject a host list instead of truncating it"
    fi
    parse_proxy_uri vless "vless://$vless_uuid@upgrade.example.com:443?type=httpupgrade&security=reality&pbk=$vless_pbk&sni=localhost&path=%2Fnative-lab&host=localhost" || fail "HTTPUpgrade with Reality should retain the supported security combination"
    if [[ ${TEST_VLESS_EXPORT_DIR:-} ]]; then printf '%s\n' "$outbound_proxy_config_json" >"$TEST_VLESS_EXPORT_DIR/httpupgrade-reality.json"; fi

    parse_proxy_uri vless "vless://$vless_uuid@quic.example.com:443?type=quic&security=tls&allowInsecure=true&quicSecurity=none&key=" || fail "QUIC with TLS and no extra encryption should parse"
    jq -e '.transport == {type:"quic"} and .tls.enabled == true and .tls.insecure == true and (.transport | has("key") | not)' <<<"$outbound_proxy_config_json" >/dev/null || fail "QUIC should omit unsupported extra-encryption fields"
    if [[ ${TEST_VLESS_EXPORT_DIR:-} ]]; then printf '%s\n' "$outbound_proxy_config_json" >"$TEST_VLESS_EXPORT_DIR/quic-tls.json"; fi
    for bad_uri in \
        "vless://$vless_uuid@quic.example.com:443?type=quic" \
        "vless://$vless_uuid@quic.example.com:443?type=quic&security=reality&pbk=$vless_pbk" \
        "vless://$vless_uuid@quic.example.com:443?type=quic&security=tls&quicSecurity=chacha20-poly1305&key=secret" \
        "vless://$vless_uuid@quic.example.com:443?type=quic&security=tls&key=secret" \
        "vless://$vless_uuid@http.example.com:443?type=http&path=" \
        "vless://$vless_uuid@http.example.com:443?type=http&host=a.example.com%2C%2Cb.example.com" \
        "vless://$vless_uuid@http.example.com:443?type=tcp&path=%2Fapi" \
        "vless://$vless_uuid@http.example.com:443?type=tcp&host=front.example.com" \
        "vless://$vless_uuid@http.example.com:443?type=tcp&headerType=http" \
        "vless://$vless_uuid@http.example.com:443?type=http&security=tls&flow=xtls-rprx-vision" \
        "vless://$vless_uuid@http.example.com:443?type=http&quicSecurity=none"; do
        if parse_proxy_uri vless "$bad_uri"; then
            fail "unsupported or invalid VLESS transport parameters should be rejected: $bad_uri"
        fi
    done
    parse_proxy_uri vless "vless://$vless_uuid@tcp.example.com:443?type=tcp&headerType=none" || fail "TCP headerType=none should remain a valid no-camouflage default"

    http_menu_uri="vless://$vless_uuid@http.example.com:443?type=h2&security=tls&allowInsecure=1&path=%2Fmenu&host=front.example.com#HTTP+Menu"
    change_output=$(printf '6\n%s\n' "$http_menu_uri" | change node-one.json outbound 2>&1) || fail "HTTP/h2 menu import should apply: $change_output"
    [[ $change_output == *"配置已应用"* && $change_output == *"HTTP+Menu"* ]] || fail "HTTP/h2 menu success should display its name: $change_output"
    jq -e '.outbound_mode == "VLESS 出站" and .outbound_proxy.config.transport == {type:"http",path:"/menu",host:["front.example.com"]}' "$meta_file" >/dev/null || fail "HTTP/h2 normalized config should be cached"
    jq -e '.outbounds[] | select(.tag == "managed_node_vless_node-one_json") | .transport == {type:"http",path:"/menu",host:["front.example.com"]}' "$is_config_json" >/dev/null || fail "HTTP/h2 transport should reach the runtime outbound"
    jq -e '.route.rules[0].action == "sniff" and (.route.rules | any(.inbound == ["node-one.json"] and .outbound == "managed_node_vless_node-one_json"))' "$is_config_json" >/dev/null || fail "HTTP/h2 should retain the node proxy route"

    upgrade_menu_uri="vless://$vless_uuid@upgrade.example.com:443?type=httpupgrade&security=tls&allowInsecure=1&path=%2Fmenu&host=upgrade.example.com#HTTPUpgrade"
    change_output=$(printf '6\n%s\n' "$upgrade_menu_uri" | change node-one.json outbound 2>&1) || fail "HTTPUpgrade menu import should apply: $change_output"
    [[ $change_output == *"配置已应用"* && $change_output == *"HTTPUpgrade"* ]] || fail "HTTPUpgrade menu success should display its name: $change_output"
    jq -e '.outbound_proxy.config.transport == {type:"httpupgrade",path:"/menu",host:"upgrade.example.com"}' "$meta_file" >/dev/null || fail "HTTPUpgrade transport and single host should be cached"
    jq -e '.outbounds[] | select(.tag == "managed_node_vless_node-one_json") | .transport == {type:"httpupgrade",path:"/menu",host:"upgrade.example.com"}' "$is_config_json" >/dev/null || fail "HTTPUpgrade transport should reach the runtime outbound"
    jq -e '.route.rules[0].action == "sniff" and (.route.rules | any(.inbound == ["node-one.json"] and .outbound == "managed_node_vless_node-one_json"))' "$is_config_json" >/dev/null || fail "HTTPUpgrade should retain the node proxy route"

    quic_menu_uri="vless://$vless_uuid@quic.example.com:443?type=quic&security=tls&allowInsecure=1&quicSecurity=none#QUIC"
    change_output=$(printf '6\n%s\n' "$quic_menu_uri" | change node-one.json outbound 2>&1) || fail "QUIC TLS menu import should apply: $change_output"
    [[ $change_output == *"配置已应用"* && $change_output == *"QUIC"* ]] || fail "QUIC menu success should display its name: $change_output"
    jq -e '.outbound_proxy.config.transport == {type:"quic"} and .outbound_proxy.config.tls.enabled == true' "$meta_file" >/dev/null || fail "QUIC TLS transport should be cached"
    jq -e '.outbounds[] | select(.tag == "managed_node_vless_node-one_json") | .transport == {type:"quic"} and .tls.enabled == true' "$is_config_json" >/dev/null || fail "QUIC TLS transport should reach the runtime outbound"
    jq -e '.route.rules[0].action == "sniff" and (.route.rules | any(.inbound == ["node-one.json"] and .outbound == "managed_node_vless_node-one_json"))' "$is_config_json" >/dev/null || fail "QUIC should retain the node proxy route"
    [[ $(restart_count) == 3 ]] || fail "each valid transport import should restart the service exactly once"

    cp "$meta_file" "$case_dir/meta.before"
    cp "$is_config_json" "$case_dir/config.before"
    export TEST_REJECT_CHECK=1
    if change_output=$(printf '6\n%s\n' "$quic_menu_uri" | change node-one.json outbound 2>&1); then
        fail "a QUIC candidate rejected by the complete config check must not apply"
    fi
    unset TEST_REJECT_CHECK
    [[ $change_output == *"完整配置校验失败"* ]] || fail "QUIC candidate check failure should be reported by complete config validation: $change_output"
    cmp -s "$case_dir/meta.before" "$meta_file" || fail "QUIC candidate check failure must preserve metadata"
    cmp -s "$case_dir/config.before" "$is_config_json" || fail "QUIC candidate check failure must preserve runtime config"
    [[ $(restart_count) == 3 ]] || fail "QUIC candidate check failure must not restart the service"

    if change_output=$(printf '6\nvless://%s@quic.example.com:443?type=quic&security=reality&pbk=%s\n' "$vless_uuid" "$vless_pbk" | change node-one.json outbound 2>&1); then
        fail "QUIC Reality replacement must be rejected"
    fi
    [[ $change_output == *"QUIC"* && $change_output == *"Reality"* ]] || fail "QUIC Reality rejection should identify the incompatible security: $change_output"
    cmp -s "$case_dir/meta.before" "$meta_file" || fail "invalid QUIC replacement must preserve metadata"
    cmp -s "$case_dir/config.before" "$is_config_json" || fail "invalid QUIC replacement must preserve runtime config"
    [[ $(restart_count) == 3 ]] || fail "invalid transport combinations must not restart the service"
    exit 0
    ;;
reject-check)
    cp "$meta_file" "$case_dir/meta.before"
    cp "$is_config_json" "$case_dir/config.before"
    export TEST_REJECT_CHECK=1
    if change_output=$(printf '5\n%s\n' "$ss_uri" | change node-one.json outbound 2>&1); then
        fail "check rejection should fail the menu operation"
    fi
    [[ $change_output == *"完整配置校验失败"* ]] || fail "check rejection should explain that the original config was retained: $change_output"
    cmp -s "$case_dir/meta.before" "$meta_file" || fail "check rejection must preserve metadata"
    cmp -s "$case_dir/config.before" "$is_config_json" || fail "check rejection must preserve the public config"
    [[ $(restart_count) == 0 ]] || fail "check rejection must not restart the service"
    exit 0
    ;;
restart-fail-recovered|restart-fail-unrecovered|inactive-service|empty-mainpid)
    cp "$meta_file" "$case_dir/meta.before"
    cp "$is_config_json" "$case_dir/config.before"
    case $TEST_SCENARIO in
        restart-fail-recovered) export RESTART_FAIL_AT=1 ;;
        restart-fail-unrecovered) export RESTART_FAIL_AT=1,2 ;;
        inactive-service) export SERVICE_ACTIVE=0 ;;
        empty-mainpid) export SERVICE_PID=0 ;;
    esac
    if change_output=$(printf '5\n%s\n' "$ss_uri" | change node-one.json outbound 2>&1); then
        fail "$TEST_SCENARIO should fail the menu operation"
    fi
    cmp -s "$case_dir/meta.before" "$meta_file" || fail "$TEST_SCENARIO must restore metadata"
    cmp -s "$case_dir/config.before" "$is_config_json" || fail "$TEST_SCENARIO must restore the public config"
    [[ $(restart_count) == 2 ]] || fail "$TEST_SCENARIO must attempt one application restart and one recovery restart"
    case $TEST_SCENARIO in
        restart-fail-recovered) [[ $change_output == *"已恢复原配置并恢复服务"* ]] || fail "recovery success should be reported accurately: $change_output" ;;
        restart-fail-unrecovered|inactive-service|empty-mainpid) [[ $change_output == *"原配置已恢复但服务恢复失败"* ]] || fail "recovery failure should be reported accurately: $change_output" ;;
    esac
    exit 0
    ;;
legacy-migration)
    jq -n '{node_name:"legacy",outbound_mode:"SS 出站",outbound_ss_server:"127.0.0.1",outbound_ss_port:"8388",outbound_ss_method:"aes-128-gcm",outbound_ss_password:"legacy-secret",outbound_ss_name:"Legacy",extra:"keep"}' >"$meta_file"
    change_output=$(printf '5\n\n' | change node-one.json outbound 2>&1)
    [[ $change_output == *"配置已应用"* ]] || fail "valid historical SS fields should be reusable: $change_output"
    jq -e '.outbound_proxy.name == "Legacy" and .outbound_proxy.config.password == "legacy-secret" and .extra == "keep" and (has("outbound_ss_server") | not) and (has("outbound_ss_port") | not) and (has("outbound_ss_method") | not) and (has("outbound_ss_password") | not) and (has("outbound_ss_name") | not)' "$meta_file" >/dev/null || fail "successful application should migrate old SS fields and preserve unrelated metadata"
    exit 0
    ;;
legacy-migration-check-fail)
    jq -n '{node_name:"legacy",outbound_mode:"SS 出站",outbound_ss_server:"127.0.0.1",outbound_ss_port:"8388",outbound_ss_method:"aes-128-gcm",outbound_ss_password:"legacy-secret",outbound_ss_name:"Legacy",extra:"keep"}' >"$meta_file"
    cp "$meta_file" "$case_dir/meta.before"
    cp "$is_config_json" "$case_dir/config.before"
    export TEST_REJECT_CHECK=1
    if change_output=$(printf '5\n\n' | change node-one.json outbound 2>&1); then
        fail "failed candidate check should not migrate old SS metadata"
    fi
    cmp -s "$case_dir/meta.before" "$meta_file" || fail "failed candidate check must preserve old SS fields exactly"
    cmp -s "$case_dir/config.before" "$is_config_json" || fail "failed candidate check must preserve the runtime config"
    [[ $(restart_count) == 0 ]] || fail "failed candidate check must not restart the service"
    exit 0
    ;;
broken-cache-replace)
    jq '.outbound_mode="SS 出站" | .outbound_proxy={name:"broken",config:{type:"vless",server:"old.example.com",server_port:443,uuid:"bad"}} | .outbound_ss_server="old.example.com"' "$meta_file" >"$case_dir/meta.bad"
    mv "$case_dir/meta.bad" "$meta_file"
    change_output=$(printf '5\n%s\n' "$ss_uri" | change node-one.json outbound 2>&1)
    [[ $change_output == *"配置已应用"* ]] || fail "a new valid link should replace a broken active cache: $change_output"
    jq -e '.outbound_proxy.config.type == "shadowsocks" and .outbound_proxy.config.password == "secret" and (has("outbound_ss_server") | not)' "$meta_file" >/dev/null || fail "replacement should install the new unified cache"
    exit 0
    ;;
broken-cache-reuse)
    jq '.outbound_mode="SS 出站" | .outbound_proxy={name:"broken",config:{type:"vless",server:"old.example.com",server_port:443,uuid:"bad"}} | .outbound_ss_server="old.example.com"' "$meta_file" >"$case_dir/meta.bad"
    mv "$case_dir/meta.bad" "$meta_file"
    jq '.outbounds += [{tag:"managed_node_ss_node-one_json",type:"shadowsocks",server:"old-upstream.example.com",server_port:8388,method:"aes-128-gcm",password:"old-secret"}] | .route.rules = [{inbound:["node-one.json"],action:"route",outbound:"managed_node_ss_node-one_json"}] + .route.rules' "$is_config_json" >"$case_dir/config.proxy"
    mv "$case_dir/config.proxy" "$is_config_json"
    cp "$is_config_json" "$case_dir/config.before"
    if change_output=$(printf '5\n\n' | change node-one.json outbound 2>&1); then
        fail "broken active cache should not be reused"
    fi
    [[ $change_output == *"没有可复用的 Shadowsocks 配置"* ]] || fail "broken unified cache should not fall back to legacy fields: $change_output"
    cmp -s "$case_dir/config.before" "$is_config_json" || fail "broken active cache must retain the existing runtime config"
    [[ $(restart_count) == 0 ]] || fail "broken active cache must not restart the service"
    exit 0
    ;;
missing-config-success|missing-config-check-fail|missing-config-restart-fail)
    rm -f "$is_config_json"
    cp "$meta_file" "$case_dir/meta.before"
    case $TEST_SCENARIO in
        missing-config-check-fail) export TEST_REJECT_CHECK=1 ;;
        missing-config-restart-fail) export RESTART_FAIL_AT=1 ;;
    esac
    if [[ $TEST_SCENARIO == missing-config-check-fail || $TEST_SCENARIO == missing-config-restart-fail ]]; then
        if change_output=$(printf '5\n%s\n' "$ss_uri" | change node-one.json outbound 2>&1); then
            fail "$TEST_SCENARIO should fail the menu operation"
        fi
        cmp -s "$case_dir/meta.before" "$meta_file" || fail "$TEST_SCENARIO must restore or retain metadata"
        [[ ! -e $is_config_json ]] || fail "$TEST_SCENARIO must preserve the original missing config state"
        [[ $(restart_count) == 0 && $TEST_SCENARIO == missing-config-check-fail ]] && exit 0
        [[ $(restart_count) == 2 ]] || fail "restart failure with a missing original config should attempt one recovery restart"
        [[ $change_output == *"已恢复原配置并恢复服务"* ]] || fail "missing config recovery should be reported accurately: $change_output"
        exit 0
    fi
    change_output=$(printf '5\n%s\n' "$ss_uri" | change node-one.json outbound 2>&1)
    [[ $change_output == *"配置已应用"* && -f $is_config_json ]] || fail "application should create a missing public config after full check: $change_output"
    [[ $(restart_count) == 1 ]] || fail "missing config success should restart once"
    exit 0
    ;;
no-files-restart-fail)
    rm -f "$is_config_json" "$meta_file"
    export RESTART_FAIL_AT=1
    if change_output=$(printf '5\n%s\n' "$ss_uri" | change node-one.json outbound 2>&1); then
        fail "restart failure should fail the operation when both original files were absent"
    fi
    [[ ! -e $is_config_json && ! -e $meta_file ]] || fail "rollback should restore both original files to absent"
    [[ $(restart_count) == 2 ]] || fail "missing file rollback should attempt one recovery restart"
    [[ $change_output == *"已恢复原配置并恢复服务"* ]] || fail "missing file rollback should report recovery success"
    exit 0
    ;;
config-install-failure)
    cp "$meta_file" "$case_dir/meta.before"
    cp "$is_config_json" "$case_dir/config.before"
    export TEST_CASE_DIR="$case_dir" TEST_SS_URI="$ss_uri"
    bash <<'READONLY'
set -o pipefail
fail() {
    echo "FAIL(${CORE_FILE}): $1"
    exit 1
}
source "$CORE_FILE"
case_dir=$TEST_CASE_DIR
is_core_dir="$case_dir/core"
is_conf_dir="$case_dir/conf"
is_config_json="$case_dir/config.json"
is_core_bin="$FAKE_CORE"
is_core_ver=1.14.0
is_dont_show_info=1
is_no_manage_msg=1
export ip=203.0.113.10 is_dont_get_ip=1
meta_file="$is_conf_dir/.quan-meta/node-one.json.meta.json"
# Simulate an unwritable public config without requiring mount namespace privileges.
mv() {
    local destination=${@: -1}
    if [[ $destination == "$is_config_json" ]]; then
        return 1
    fi
    command mv "$@"
}
if change_output=$(printf '5\n%s\n' "$TEST_SS_URI" | change node-one.json outbound 2>&1); then
    fail "public config replacement failure should fail the menu operation"
fi
cmp -s "$case_dir/meta.before" "$meta_file" || fail "public config replacement failure must restore the already installed metadata"
cmp -s "$case_dir/config.before" "$is_config_json" || fail "public config replacement failure must preserve the public config"
[[ $(grep -c '^restart ' "$SERVICE_LOG" 2>/dev/null || true) == 0 ]] || fail "public config replacement failure must not restart the service"
READONLY
    [[ $? == 0 ]] || fail "public config replacement failure test did not complete"
    exit 0
    ;;
file-restore-failure)
    cp "$is_config_json" "$case_dir/config.before"
    export TEST_CASE_DIR="$case_dir" TEST_SS_URI="$ss_uri"
    export RESTART_BLOCK_MARKER="$case_dir/config-restore-block"
    rm -f "$RESTART_BLOCK_MARKER"
    bash <<'RESTOREFAIL'
set -o pipefail
fail() {
    echo "FAIL(${CORE_FILE}): $1"
    exit 1
}
source "$CORE_FILE"
case_dir=$TEST_CASE_DIR
is_core_dir="$case_dir/core"
is_conf_dir="$case_dir/conf"
is_config_json="$case_dir/config.json"
is_core_bin="$FAKE_CORE"
is_core_ver=1.14.0
is_dont_show_info=1
is_no_manage_msg=1
export ip=203.0.113.10 is_dont_get_ip=1
meta_file="$is_conf_dir/.quan-meta/node-one.json.meta.json"
# Fail the config restore only after the first restart has already been attempted.
mv() {
    local destination=${@: -1}
    if [[ $destination == "$is_config_json" && -f $RESTART_BLOCK_MARKER ]]; then
        return 1
    fi
    command mv "$@"
}
cp "$meta_file" "$case_dir/meta.before"
if change_output=$(printf '5\n%s\n' "$TEST_SS_URI" | change node-one.json outbound 2>&1); then
    fail "file restore failure should fail the menu operation"
fi
[[ $change_output == *"重启失败且文件恢复失败"* && $change_output == *"$is_config_json"* && $change_output == *"原配置恢复重启已完成"* ]] || fail "file restore failure must name the file and distinguish recovery restart status: $change_output"
cmp -s "$case_dir/meta.before" "$meta_file" || fail "metadata should be restored even when config restoration fails"
[[ $(grep -c '^restart ' "$SERVICE_LOG" 2>/dev/null || true) == 2 ]] || fail "file restore failure should still attempt one recovery restart"
RESTOREFAIL
    [[ $? == 0 ]] || fail "file restore failure test did not complete"
    exit 0
    ;;
multiple-nodes)
    change_output=$(printf '5\n%s\n' "$ss_uri" | change node-one.json outbound 2>&1)
    [[ $change_output == *"配置已应用"* ]] || fail "first node proxy setup failed: $change_output"
    cat >"$is_conf_dir/node-two.json" <<'EOF'
{"inbounds":[{"tag":"node-two-main","type":"shadowsocks"},{"tag":"node-two-alt","type":"shadowsocks"}]}
EOF
    jq --arg name "Second" '.outbound_proxy.name = $name | .outbound_mode = "SS 出站"' "$meta_file" >"$is_conf_dir/.quan-meta/node-two.json.meta.json"
    sync_runtime_node_outbound_modes || fail "multiple node synchronization should succeed: $runtime_sync_error"
    cp "$is_config_json" "$case_dir/config.synced"
    jq -e '.outbounds | any(.tag == "managed_node_ss_node-one_json" and .server == "127.0.0.1") and any(.tag == "managed_node_ss_node-two_json" and .server == "127.0.0.1")' "$is_config_json" >/dev/null || fail "same-upstream nodes should receive independent managed outbounds"
    jq -e '[.route.rules[] | select(.outbound == "managed_node_ss_node-two_json") | .inbound] == [["node-two-main","node-two-alt"]]' "$is_config_json" >/dev/null || fail "each node route should use all actual inbound tags"
    jq '.outbound_proxy.config.server = "upstream-two.example.com" | .outbound_proxy.config.password = "second-secret"' "$is_conf_dir/.quan-meta/node-two.json.meta.json" >"$case_dir/node-two-meta.json"
    mv "$case_dir/node-two-meta.json" "$is_conf_dir/.quan-meta/node-two.json.meta.json"
    sync_runtime_node_outbound_modes || fail "different-upstream synchronization should succeed: $runtime_sync_error"
    jq -e '.outbounds | any(.tag == "managed_node_ss_node-one_json" and .server == "127.0.0.1" and .password == "secret") and any(.tag == "managed_node_ss_node-two_json" and .server == "upstream-two.example.com" and .password == "second-secret")' "$is_config_json" >/dev/null || fail "upstream replacement should affect only its own node"
    cp "$is_config_json" "$case_dir/config.synced"
    sync_runtime_node_outbound_modes || fail "repeated synchronization should succeed: $runtime_sync_error"
    cmp -s "$case_dir/config.synced" "$is_config_json" || fail "repeated synchronization should be idempotent"
    exit 0
    ;;
tag-collision)
    proxy_config='{"type":"shadowsocks","server":"127.0.0.1","server_port":8388,"method":"aes-128-gcm","password":"secret"}'
    for cfg in node@one.json node_one.json; do
        printf '{"inbounds":[{"tag":"%s","type":"shadowsocks"}]}\n' "$cfg" >"$is_conf_dir/$cfg"
        jq -cn --argjson config "$proxy_config" '{outbound_mode:"SS 出站",outbound_proxy:{name:"Collision",config:$config}}' >"$is_conf_dir/.quan-meta/$cfg.meta.json"
    done
    cp "$is_config_json" "$case_dir/config.before"
    if sync_runtime_node_outbound_modes; then
        fail "sanitized managed tag collision should fail synchronization"
    fi
    [[ $runtime_sync_error == *"tag 冲突"* ]] || fail "tag collision should be explicit: $runtime_sync_error"
    cmp -s "$case_dir/config.before" "$is_config_json" || fail "tag collision must leave the public config unchanged"
    exit 0
    ;;
direct-switches)
    change_output=$(printf '5\n%s\n' "$ss_uri" | change node-one.json outbound 2>&1)
    [[ $change_output == *"配置已应用"* ]] || fail "setup SS application failed: $change_output"
    for entry in '1 V6优先 direct_v6_pref' '2 V4优先 direct_v4_pref' '3 仅V4 direct_v4_only' '4 仅V6 direct_v6_only'; do
        read -r choice mode tag <<<"$entry"
        change_output=$(printf '%s\n' "$choice" | change node-one.json outbound 2>&1)
        [[ $change_output == *"配置已应用"* ]] || fail "direct mode $mode failed: $change_output"
        jq -e --arg mode "$mode" --arg tag "$tag" '.outbound_mode == $mode and .outbound_proxy.config.password == "secret"' "$meta_file" >/dev/null || fail "direct mode $mode should retain the latest proxy cache"
        jq -e --arg inbound "node-one.json" --arg outbound "$tag" '.route.rules[0].action == "sniff" and .route.rules[0].inbound == [$inbound] and .route.rules[1].action == "resolve" and .route.rules[2].action == "hijack-dns" and .route.rules[3].inbound == [$inbound] and .route.rules[3].outbound == $outbound and .route.rules[4].outbound == "direct"' "$is_config_json" >/dev/null || fail "direct mode $mode should follow DNS rules, precede the broad direct rule, and preserve the original DNS behavior"
    done
    change_output=$(printf '5\n\n' | change node-one.json outbound 2>&1)
    [[ $change_output == *"配置已应用"* ]] || fail "cached SS should be reusable after direct mode switches: $change_output"
    jq -e '.outbound_mode == "SS 出站" and .outbound_proxy.config.password == "secret"' "$meta_file" >/dev/null || fail "reusing the cache should reactivate the same SS configuration"
    jq -e '.outbounds[] | select(.tag == "managed_node_ss_node-one_json") | .password == "secret"' "$is_config_json" >/dev/null || fail "reusing the cache should restore the SS runtime outbound"
    exit 0
    ;;
compatibility-aliases)
    change_output=$(printf '5\n%s\n' "$ss_uri" | change node-one.json outbound-mode 2>&1)
    [[ $change_output == *"配置已应用"* ]] || fail "outbound-mode compatibility alias should apply SS: $change_output"
    change_output=$(printf '3\n' | change node-one.json mode 2>&1)
    [[ $change_output == *"配置已应用"* ]] || fail "non-Snell mode compatibility alias should select direct mode: $change_output"
    jq -e '.outbound_mode == "仅V4" and .outbound_proxy.config.password == "secret"' "$meta_file" >/dev/null || fail "non-Snell mode alias should preserve the proxy cache"
    change_output=$(printf '5\n\n' | change node-one.json mode 2>&1)
    [[ $change_output == *"配置已应用"* ]] || fail "non-Snell mode alias should reuse cached SS: $change_output"
    exit 0
    ;;
openrc-success|openrc-fail-recovered)
    is_systemd=
    is_openrc=1
    cp "$meta_file" "$case_dir/meta.before"
    cp "$is_config_json" "$case_dir/config.before"
    [[ $TEST_SCENARIO != openrc-fail-recovered ]] || export RESTART_FAIL_AT=1
    if [[ $TEST_SCENARIO == openrc-success ]]; then
        change_output=$(printf '5\n%s\n' "$ss_uri" | change node-one.json outbound 2>&1)
        [[ $change_output == *"配置已应用"* ]] || fail "OpenRC success should apply the new config: $change_output"
        [[ $(grep -c '^sing-box restart$' "$SERVICE_LOG") == 1 ]] || fail "OpenRC success should restart once"
        grep -q '^sing-box status$' "$SERVICE_LOG" || fail "OpenRC success should verify service status"
    else
        if change_output=$(printf '5\n%s\n' "$ss_uri" | change node-one.json outbound 2>&1); then
            fail "OpenRC restart failure should fail the menu operation"
        fi
        cmp -s "$case_dir/meta.before" "$meta_file" || fail "OpenRC restart failure must restore metadata"
        cmp -s "$case_dir/config.before" "$is_config_json" || fail "OpenRC restart failure must restore the public config"
        [[ $(grep -c '^sing-box restart$' "$SERVICE_LOG") == 2 ]] || fail "OpenRC restart failure should attempt one recovery restart"
        [[ $change_output == *"已恢复原配置并恢复服务"* ]] || fail "OpenRC recovery should be reported: $change_output"
    fi
    exit 0
    ;;
sync-failure-no-restart)
    jq '.outbound_mode="SS 出站" | .outbound_proxy={name:"broken",config:{type:"vless",server:"bad",server_port:443,uuid:"bad"}}' "$meta_file" >"$case_dir/meta.bad"
    mv "$case_dir/meta.bad" "$meta_file"
    cp "$is_config_json" "$case_dir/config.before"
    if change_output=$(create config.json 2>&1); then
        fail "config rebuild with a broken active cache should fail"
    fi
    [[ $change_output == *"节点代理路由同步失败"* ]] || fail "config rebuild should surface the synchronization failure: $change_output"
    cmp -s "$case_dir/config.before" "$is_config_json" || fail "failed config rebuild must preserve the public config"
    [[ $(restart_count) == 0 ]] || fail "sync failure must stop the caller before service restart"
    exit 0
    ;;
dns-sync-fail)
    jq '.outbound_mode="SS 出站" | .outbound_proxy={name:"broken",config:{type:"vless",server:"bad",server_port:443,uuid:"bad"}}' "$meta_file" >"$case_dir/meta.bad"
    mv "$case_dir/meta.bad" "$meta_file"
    cp "$is_config_json" "$case_dir/config.before"
    dns_script="$(dirname "$CORE_FILE")/src/dns.sh"
    [[ -f $dns_script ]] || dns_script="$(dirname "$CORE_FILE")/dns.sh"
    source "$dns_script"
    if change_output=$(dns_set none 2>&1); then
        fail "DNS update with a broken active cache should fail"
    fi
    [[ $change_output == *"节点代理路由同步失败"* ]] || fail "DNS update should surface synchronization failure: $change_output"
    cmp -s "$case_dir/config.before" "$is_config_json" || fail "failed DNS update must preserve the public config"
    [[ $(restart_count) == 0 ]] || fail "DNS sync failure must stop before service restart"
    exit 0
    ;;
lifecycle-port-migration|lifecycle-migration-check-fail|lifecycle-migration-restart-fail)
    proxy_config='{"type":"vless","server":"upstream.example.com","server_port":443,"uuid":"11111111-1111-4111-8111-111111111111","packet_encoding":"packetaddr","tls":{"enabled":true,"server_name":"sni.example.com","alpn":["h2","http/1.1"],"utls":{"enabled":true,"fingerprint":"chrome"}}}'
    jq --argjson config "$proxy_config" '.outbound_mode="VLESS 出站" | .outbound_proxy={name:"Extended cache",config:$config} | .custom="keep"' "$meta_file" >"$case_dir/meta.with-proxy"
    mv "$case_dir/meta.with-proxy" "$meta_file"
    sync_runtime_node_outbound_modes || fail "initial proxy sync failed: $runtime_sync_error"
    cp "$is_conf_dir/node-one.json" "$case_dir/node.before"
    cp "$meta_file" "$case_dir/meta.before"
    cp "$is_config_json" "$case_dir/config.before"
    [[ $TEST_SCENARIO != lifecycle-migration-check-fail ]] || export TEST_REJECT_CHECK=1
    [[ $TEST_SCENARIO != lifecycle-migration-restart-fail ]] || export RESTART_FAIL_AT=1
    if [[ $TEST_SCENARIO == lifecycle-port-migration ]]; then
        change_output=$(change node-one.json port 12346 2>&1)
        [[ $change_output == *"配置已应用"* ]] || fail "port migration should apply and confirm restart: $change_output"
        new_node=$(find "$is_conf_dir" -maxdepth 1 -name '*-12346.json' -print -quit)
        [[ $new_node && -f $new_node ]] || fail "port migration should install the new node config"
        new_cfg=${new_node##*/}
        new_meta="$is_conf_dir/.quan-meta/$new_cfg.meta.json"
        [[ ! -e "$is_conf_dir/node-one.json" && ! -e "$is_conf_dir/.quan-meta/node-one.json.meta.json" ]] || fail "port migration should remove the old node association"
        jq -e --argjson expected "$proxy_config" '.outbound_mode == "VLESS 出站" and .outbound_proxy.config == $expected and .custom == "keep"' "$new_meta" >/dev/null || fail "port migration must preserve the complete native proxy cache and unrelated metadata"
        jq -e --arg cfg "$new_cfg" --argjson expected "$proxy_config" '.outbounds | any(.tag == ("managed_node_vless_" + ($cfg | gsub("[^A-Za-z0-9_-]";"_"))) and .server == $expected.server and .tls == $expected.tls and .packet_encoding == $expected.packet_encoding)' "$is_config_json" >/dev/null || { jq -c '{outbounds:[.outbounds[]?|select((.tag//"")|startswith("managed_node_vless_"))|{tag,server,packet_encoding,tls}],rules:[.route.rules[]?|select((.outbound//"")|startswith("managed_node_vless_"))]}' "$is_config_json"; fail "port migration must bind the complete outbound to the new node name: $new_cfg"; }
        jq -e --arg cfg "$new_cfg" '.route.rules | any(.inbound == [$cfg] and .outbound == ("managed_node_vless_" + ($cfg | gsub("[^A-Za-z0-9_-]";"_"))))' "$is_config_json" >/dev/null || fail "port migration must bind the route to the new actual inbound tag"
        [[ $(restart_count) == 1 ]] || fail "successful port migration should restart once"
    else
        if change_output=$(change node-one.json port 12346 2>&1); then
            fail "$TEST_SCENARIO should fail the migration"
        fi
        cmp -s "$case_dir/node.before" "$is_conf_dir/node-one.json" || fail "$TEST_SCENARIO must restore the original node config"
        cmp -s "$case_dir/meta.before" "$meta_file" || fail "$TEST_SCENARIO must restore the original metadata"
        cmp -s "$case_dir/config.before" "$is_config_json" || fail "$TEST_SCENARIO must restore the original public config"
        [[ ! -e "$is_conf_dir/Shadowsocks-12346.json" ]] || fail "$TEST_SCENARIO must remove the candidate node config"
        if [[ $TEST_SCENARIO == lifecycle-migration-check-fail ]]; then
            [[ $(restart_count) == 0 ]] || fail "candidate check failure must stop before restart"
        else
            [[ $(restart_count) == 2 ]] || fail "restart failure should attempt exactly one recovery restart"
            [[ $change_output == *"已恢复原配置并恢复服务"* ]] || fail "restart rollback should be reported accurately: $change_output"
        fi
    fi
    exit 0
    ;;
delete-proxy)
    change_output=$(printf '5\n%s\n' "$ss_uri" | change node-one.json outbound 2>&1)
    [[ $change_output == *"配置已应用"* ]] || fail "proxy setup failed: $change_output"
    change_output=$(change node-one.json port 12346 2>&1)
    [[ $change_output == *"节点配置已应用"* ]] || fail "SS menu configuration should survive port migration: $change_output"
    new_node=$(find "$is_conf_dir" -maxdepth 1 -name '*-12346.json' -print -quit)
    [[ $new_node && -f $new_node ]] || fail "SS port migration should install the new node config"
    new_cfg=${new_node##*/}
    outbound_tag=$(runtime_node_ss_outbound_tag "$new_cfg")
    meta_file="$is_conf_dir/.quan-meta/$new_cfg.meta.json"
    jq -e '.outbound_mode == "SS 出站" and .outbound_proxy.config.password == "secret"' "$meta_file" >/dev/null || fail "SS port migration must preserve the imported cache"
    jq '.outbounds += [{tag:"custom-preserve",type:"direct"}]' "$is_config_json" >"$case_dir/config.custom"
    mv "$case_dir/config.custom" "$is_config_json"
    sync_runtime_node_outbound_modes || fail "pre-delete sync failed: $runtime_sync_error"
    del "$new_cfg" >/dev/null 2>&1
    wait
    [[ ! -e "$new_node" && ! -e "$meta_file" && ! -e "$is_conf_dir/node-one.json" ]] || fail "node deletion must remove the migrated node and its metadata"
    jq -e --arg tag "$outbound_tag" '(.outbounds | any(.tag == $tag) | not) and (.route.rules | any(.outbound == $tag) | not) and (.outbounds | any(.tag == "custom-preserve"))' "$is_config_json" >/dev/null || fail "node deletion must remove only its managed outbound and route"
    [[ $(restart_count) == 3 ]] || fail "successful node deletion should restart once after the apply and migration"
    exit 0
    ;;
delete-sync-fail)
    change_output=$(printf '5\n%s\n' "$ss_uri" | change node-one.json outbound 2>&1)
    [[ $change_output == *"配置已应用"* ]] || fail "proxy setup failed: $change_output"
    cat >"$is_conf_dir/node-two.json" <<'EOF'
{"inbounds":[{"tag":"node-two","type":"shadowsocks"}]}
EOF
    jq '.outbound_mode="SS 出站" | .outbound_proxy={name:"broken",config:{type:"vless",server:"bad",server_port:443,uuid:"bad"}}' "$meta_file" >"$case_dir/meta.bad"
    mv "$case_dir/meta.bad" "$is_conf_dir/.quan-meta/node-two.json.meta.json"
    cp "$is_conf_dir/node-one.json" "$case_dir/node.before"
    cp "$meta_file" "$case_dir/meta.before"
    cp "$is_config_json" "$case_dir/config.before"
    if change_output=$(del node-one.json 2>&1); then
        fail "delete with an invalid remaining proxy association should fail"
    fi
    cmp -s "$case_dir/node.before" "$is_conf_dir/node-one.json" || fail "failed deletion must restore the node config"
    cmp -s "$case_dir/meta.before" "$meta_file" || fail "failed deletion must restore the node metadata"
    cmp -s "$case_dir/config.before" "$is_config_json" || fail "failed deletion must preserve the public config"
    [[ $(restart_count) == 1 ]] || fail "failed deletion must not restart after the setup apply"
    exit 0
    ;;
rebuild-preserves-cache)
    change_output=$(printf '6\nvless://11111111-1111-4111-8111-111111111111@upstream.example.com:443?security=tls&sni=sni.example.com&type=tcp#VLESS\n' | change node-one.json outbound 2>&1)
    [[ $change_output == *"配置已应用"* ]] || fail "VLESS setup failed: $change_output"
    change_output=$(change node-one.json port 12346 2>&1)
    [[ $change_output == *"节点配置已应用"* ]] || fail "VLESS menu configuration should survive port migration: $change_output"
    new_node=$(find "$is_conf_dir" -maxdepth 1 -name '*-12346.json' -print -quit)
    [[ $new_node && -f $new_node ]] || fail "VLESS port migration should install the new node config"
    new_cfg=${new_node##*/}
    outbound_tag=$(runtime_node_vless_outbound_tag "$new_cfg")
    meta_file="$is_conf_dir/.quan-meta/$new_cfg.meta.json"
    cp "$meta_file" "$case_dir/meta.before"
    if ! change_output=$(create config.json 2>&1); then
        fail "public config rebuild should succeed with a valid VLESS cache: $change_output"
    fi
    cmp -s "$case_dir/meta.before" "$meta_file" || fail "public config rebuild must preserve node metadata"
    jq -e --arg tag "$outbound_tag" '.outbounds | any(.tag == $tag and .server == "upstream.example.com")' "$is_config_json" >/dev/null || fail "public config rebuild must restore the active VLESS outbound"
    jq -e --arg cfg "$new_cfg" --arg tag "$outbound_tag" '.route.rules | any(.inbound == [$cfg] and .outbound == $tag)' "$is_config_json" >/dev/null || fail "public config rebuild must restore the migrated node route"
    wait
    [[ $(restart_count) == 3 ]] || fail "rebuild should restart once after the proxy apply and node migration"
    exit 0
    ;;
lifecycle-protocol-migration)
    change_output=$(printf '6\nvless://11111111-1111-4111-8111-111111111111@upstream.example.com:443?security=tls&sni=sni.example.com&type=tcp#VLESS\n' | change node-one.json outbound 2>&1)
    [[ $change_output == *"配置已应用"* ]] || fail "VLESS setup failed: $change_output"
    change_output=$(change node-one.json new snell 12346 abcdefghijkl 6 2>&1)
    [[ $change_output == *"节点配置已应用"* ]] || fail "protocol migration should confirm the new node config: $change_output"
    new_cfg=snell-12346.json
    meta_file="$is_conf_dir/.quan-meta/$new_cfg.meta.json"
    [[ -f "$is_conf_dir/$new_cfg" && ! -e "$is_conf_dir/node-one.json" && -f $meta_file ]] || fail "protocol migration should move the node and metadata together"
    jq -e '.outbound_mode == "VLESS 出站" and .outbound_proxy.config.type == "vless" and .outbound_proxy.config.server == "upstream.example.com"' "$meta_file" >/dev/null || fail "protocol migration must retain the VLESS cache"
    outbound_tag=$(runtime_node_vless_outbound_tag "$new_cfg")
    jq -e --arg cfg "$new_cfg" --arg tag "$outbound_tag" '.outbounds | any(.tag == $tag and .server == "upstream.example.com")' "$is_config_json" >/dev/null || fail "protocol migration must recreate the VLESS outbound under the new tag"
    jq -e --arg cfg "$new_cfg" --arg tag "$outbound_tag" '.route.rules | any(.inbound == [$cfg] and .outbound == $tag)' "$is_config_json" >/dev/null || fail "protocol migration must use the new actual inbound tag"
    exit 0
    ;;
new-node-default-outbound)
    add ss 41601 'test-password' aes-128-gcm >/dev/null 2>&1 || fail "add ss should succeed"
    new_cfg="Shadowsocks-41601.json"
    new_meta="$is_conf_dir/.quan-meta/$new_cfg.meta.json"
    [[ -f "$is_conf_dir/$new_cfg" ]] || fail "new node config file should exist: $new_cfg"
    [[ -f "$new_meta" ]] || fail "new node metadata file should exist: $new_meta"
    jq -e '.outbound_mode == "V4优先"' "$new_meta" >/dev/null || fail "new node should have outbound_mode V4优先 in metadata"
    display=$(current_outbound_mode_display "$new_cfg")
    [[ "$display" == "IPv4 优先" ]] || fail "new node display should be IPv4 优先, got: $display"
    jq -e '.outbounds | any(.tag == "direct_v4_pref" and .domain_resolver.strategy == "prefer_ipv4")' "$is_config_json" >/dev/null || fail "runtime config must include direct_v4_pref outbound"
    jq -e --arg cfg "$new_cfg" '.route.rules | any(.inbound == [$cfg] and .outbound == "direct_v4_pref")' "$is_config_json" >/dev/null || fail "runtime config must route new node to direct_v4_pref"
    exit 0
    ;;
legacy-node-upgrade-default-outbound)
    cat >"$is_conf_dir/legacy-one.json" <<'EOF'
{"inbounds":[{"tag":"legacy-one.json","type":"shadowsocks","listen":"::","listen_port":41602,"method":"aes-128-gcm","password":"legacy-one-secret"}]}
EOF
    cat >"$is_conf_dir/legacy-two.json" <<'EOF'
{"inbounds":[{"tag":"legacy-two.json","type":"shadowsocks","listen":"::","listen_port":41603,"method":"aes-128-gcm","password":"legacy-two-secret"}]}
EOF
    jq -n '{node_name:"LegacyTwo",entry_addr:"legacy2.example.com",custom:"preserve"}' >"$is_conf_dir/.quan-meta/legacy-two.json.meta.json"

    display_one=$(current_outbound_mode_display "legacy-one.json")
    [[ "$display_one" == "IPv4 优先" ]] || fail "legacy-one display without metadata should be IPv4 优先, got: $display_one"
    display_two=$(current_outbound_mode_display "legacy-two.json")
    [[ "$display_two" == "IPv4 优先" ]] || fail "legacy-two display without outbound_mode should be IPv4 优先, got: $display_two"

    sync_runtime_node_outbound_modes || fail "synchronizing runtime node outbound modes for legacy nodes should succeed"

    meta_one="$is_conf_dir/.quan-meta/legacy-one.json.meta.json"
    meta_two="$is_conf_dir/.quan-meta/legacy-two.json.meta.json"
    [[ -f "$meta_one" ]] || fail "legacy-one metadata should be generated on sync"
    jq -e '.outbound_mode == "V4优先"' "$meta_one" >/dev/null || fail "legacy-one should have outbound_mode V4优先"
    jq -e '.outbound_mode == "V4优先" and .node_name == "LegacyTwo" and .entry_addr == "legacy2.example.com" and .custom == "preserve"' "$meta_two" >/dev/null || fail "legacy-two should preserve metadata and have outbound_mode V4优先"

    jq -e '.outbounds | any(.tag == "direct_v4_pref" and .domain_resolver.strategy == "prefer_ipv4")' "$is_config_json" >/dev/null || fail "runtime config must include direct_v4_pref outbound"
    jq -e '.route.rules | any(.inbound == ["legacy-one.json"] and .outbound == "direct_v4_pref")' "$is_config_json" >/dev/null || fail "legacy-one should route to direct_v4_pref"
    jq -e '.route.rules | any(.inbound == ["legacy-two.json"] and .outbound == "direct_v4_pref")' "$is_config_json" >/dev/null || fail "legacy-two should route to direct_v4_pref"
    exit 0
    ;;
sniff-and-custom-rule-priority-block-cn-off)
    cat >"$is_conf_dir/node-proxy.json" <<'EOF'
{"inbounds":[{"tag":"node-proxy.json","type":"shadowsocks","listen":"::","listen_port":41701,"method":"aes-128-gcm","password":"proxy-secret"}]}
EOF
    jq -n --arg uri "$ss_uri" '{outbound_mode:"SS 出站",outbound_proxy:{name:"Upstream",config:{type:"shadowsocks",server:"127.0.0.1",server_port:8388,method:"aes-128-gcm",password:"secret"}}}' >"$is_conf_dir/.quan-meta/node-proxy.json.meta.json"

    cat >"$is_conf_dir/relay-20000.json" <<'EOF'
{"inbounds":[{"tag":"relay-20000.json","type":"direct","listen":"::","listen_port":20000,"override_address":"203.0.113.88","override_port":30000}]}
EOF

    cat >"$is_config_json" <<'EOF'
{"dns":{},"route":{"default_domain_resolver":"local","rules":[{"domain_suffix":["youtube.com"],"action":"route","outbound":"special-outbound"},{"action":"route","outbound":"direct"}]},"outbounds":[{"tag":"direct","type":"direct"},{"tag":"special-outbound","type":"direct"}]}
EOF

    sync_runtime_node_outbound_modes || fail "sync_runtime_node_outbound_modes failed"

    jq -e '.route.rules[0].action == "sniff"' "$is_config_json" >/dev/null || fail "rule 0 must be sniff"
    jq -e '([.route.rules[0].inbound[]] | sort) == ["node-one.json","node-proxy.json"]' "$is_config_json" >/dev/null || fail "sniff rule must include all managed nodes and exclude relay: $(jq -c '.route.rules[0]' "$is_config_json")"

    jq -e '.route.rules[1].domain_suffix == ["youtube.com"] and .route.rules[1].outbound == "special-outbound"' "$is_config_json" >/dev/null || fail "custom YouTube rule must precede node default outbounds"

    jq -e '.route.rules | any(.inbound == ["node-proxy.json"] and .outbound == "managed_node_ss_node-proxy_json")' "$is_config_json" >/dev/null || fail "node-proxy route missing"
    jq -e '.route.rules | any(.inbound == ["node-one.json"] and .outbound == "direct_v4_pref")' "$is_config_json" >/dev/null || fail "node-one route missing"

    jq -e '
        ([.route.rules[] | .action == "sniff"] | index(true))
        < ([.route.rules[] | .outbound == "special-outbound"] | index(true))
        and
        ([.route.rules[] | .outbound == "special-outbound"] | index(true))
        < ([.route.rules[] | .outbound == "managed_node_ss_node-proxy_json"] | index(true))
        and
        ([.route.rules[] | .outbound == "managed_node_ss_node-proxy_json"] | index(true))
        < ([.route.rules[] | .outbound == "direct"] | index(true))
    ' "$is_config_json" >/dev/null || fail "rule ordering violation when block-cn is off"

    jq -e '.route.rules | any(.inbound // [] | any(. == "relay-20000.json")) | not' "$is_config_json" >/dev/null || fail "relay inbound must not be scoped in proxy or sniff rules"
    exit 0
    ;;
sniff-and-relay-isolation-block-cn-on)
    mkdir -p "$is_core_dir"
    : >"$is_core_dir/.block-cn-enabled"

    cat >"$is_conf_dir/node-proxy.json" <<'EOF'
{"inbounds":[{"tag":"node-proxy.json","type":"shadowsocks","listen":"::","listen_port":41702,"method":"aes-128-gcm","password":"proxy-secret-2"}]}
EOF
    jq -n --arg uri "$ss_uri" '{outbound_mode:"SS 出站",outbound_proxy:{name:"Upstream",config:{type:"shadowsocks",server:"127.0.0.1",server_port:8388,method:"aes-128-gcm",password:"secret"}}}' >"$is_conf_dir/.quan-meta/node-proxy.json.meta.json"

    cat >"$is_conf_dir/relay-20001.json" <<'EOF'
{"inbounds":[{"tag":"relay-20001.json","type":"direct","listen":"::","listen_port":20001,"override_address":"223.5.5.5","override_port":53}]}
EOF

    cat >"$is_config_json" <<'EOF'
{"dns":{},"route":{"default_domain_resolver":"local","rules":[{"domain_suffix":["netflix.com"],"action":"route","outbound":"netflix-proxy"},{"action":"route","outbound":"direct"}]},"outbounds":[{"tag":"direct","type":"direct"},{"tag":"netflix-proxy","type":"direct"}]}
EOF

    sync_runtime_node_outbound_modes || fail "sync_runtime_node_outbound_modes failed"

    jq -e '.route.rules[0].action == "sniff"' "$is_config_json" >/dev/null || fail "rule 0 must be sniff"
    jq -e '([.route.rules[0].inbound[]] | sort) == ["node-one.json","node-proxy.json"]' "$is_config_json" >/dev/null || fail "sniff rule must include all managed nodes and exclude relay: $(jq -c '.route.rules[0]' "$is_config_json")"

    jq -e '.route.rules[1].domain_suffix == ["netflix.com"] and .route.rules[1].outbound == "netflix-proxy"' "$is_config_json" >/dev/null || fail "custom Netflix rule must be at position 1"

    # 官方 @cn 规则集 + resolve 仅作用于直连出站节点（node-one），代理出站节点（node-proxy）完全透传
    jq -e '[.route.rule_set[]?.tag] | sort == ["geoip-cn","geosite-apple@cn","geosite-cn","geosite-google@cn","geosite-microsoft@cn"]' "$is_config_json" >/dev/null || fail "five official rule sets must be declared: $(jq -c '.route.rule_set' "$is_config_json")"
    jq -e '[.http_clients[]? | select(.tag == "direct-client")] | length == 1' "$is_config_json" >/dev/null || fail "direct-client http client must be declared"
    jq -e '[.route.rules[] | select(.action == "resolve" and .server != null) | {strategy, inbound}] == [{"strategy":"prefer_ipv4","inbound":["node-one.json"]}]' "$is_config_json" >/dev/null || fail "resolve must be scoped to the direct managed inbound only: $(jq -c '.route.rules' "$is_config_json")"
    jq -e '.route.rules | any(.ip_is_private == true and .action == "reject" and .inbound == ["node-one.json"])' "$is_config_json" >/dev/null || fail "private reject must be scoped to the direct managed inbound"
    jq -e '.route.rules | any(.rule_set == ["geoip-cn"] and .action == "reject" and .inbound == ["node-one.json"])' "$is_config_json" >/dev/null || fail "geoip-cn reject must be scoped to the direct managed inbound"
    jq -e '.route.rules | any(.type == "logical" and .mode == "and" and .action == "reject" and (has("inbound") | not) and any(.rules[]; .inbound == ["node-one.json"]) and any(.rules[]; .rule_set == ["geosite-cn"]) and any(.rules[]; .rule_set == ["geosite-apple@cn","geosite-google@cn","geosite-microsoft@cn"] and .invert == true))' "$is_config_json" >/dev/null || fail "@cn exclusion logical rule must be scoped to the direct managed inbound: $(jq -c '.route.rules' "$is_config_json")"
    jq -e '.route.rules | any(.action == "reject" and .inbound == ["node-proxy.json"]) | not' "$is_config_json" >/dev/null || fail "proxy outbound node must never receive block-cn rejections"
    jq -e '[.route.rules[] | select(.action == "reject" and .type != "logical" and ((.inbound // []) | length == 0))] | length == 0' "$is_config_json" >/dev/null || fail "must never generate global block rules without inbound scope"
    jq -e '[.route.rules[] | select(.rule_set == ["geosite-cn","geoip-cn"])] | length == 0' "$is_config_json" >/dev/null || fail "legacy combined cn rule set must not be emitted"

    jq -e '.route.rules | any(.inbound // [] | any(. == "relay-20001.json")) | not' "$is_config_json" >/dev/null || fail "relay inbound must not be scoped in any route rules"

    rm -f "$is_core_dir/.block-cn-enabled"
    exit 0
    ;;
empty-nodes-sniff-handling)
    rm -f "$is_conf_dir"/node-*.json "$is_conf_dir/.quan-meta"/node-*.meta.json
    cat >"$is_conf_dir/relay-30000.json" <<'EOF'
{"inbounds":[{"tag":"relay-30000.json","type":"direct","listen":"::","listen_port":30000,"override_address":"1.1.1.1","override_port":53}]}
EOF
    cat >"$is_config_json" <<'EOF'
{"dns":{},"route":{"default_domain_resolver":"local","rules":[{"action":"route","outbound":"direct"}]},"outbounds":[{"tag":"direct","type":"direct"}]}
EOF

    sync_runtime_node_outbound_modes || fail "sync with zero nodes should succeed"
    jq -e '.route.rules | any(.action == "sniff") | not' "$is_config_json" >/dev/null || fail "no managed sniff rule should be injected when 0 managed nodes exist"
    exit 0
    ;;
block-cn-atomic-outbound-switch)
    mkdir -p "$is_core_dir"
    : >"$is_core_dir/.block-cn-enabled"
    printf '%s\n' '{"action":"route","outbound":"direct","domain":["connectivitycheck.gstatic.com"]}' >"$is_core_dir/.cn-whitelist.json"

    cat >"$is_config_json" <<'EOF'
{"dns":{},"route":{"default_domain_resolver":"local","rules":[{"domain_suffix":["netflix.com"],"action":"route","outbound":"netflix-proxy"},{"inbound":["node-one.json"],"domain":["custom.example"],"action":"route","outbound":"direct"},{"inbound":["node-one.json","unmanaged-inbound.json"],"action":"route","outbound":"direct"},{"action":"route","outbound":"direct"}]},"outbounds":[{"tag":"direct","type":"direct"},{"tag":"netflix-proxy","type":"direct"}]}
EOF

    sync_runtime_node_outbound_modes || fail "initial sync failed"

    # 断言 1：历史缓存白名单被静默清理，旧宽泛白名单规则不再生成
    [[ ! -e "$is_core_dir/.cn-whitelist.json" ]] || fail "legacy cn whitelist cache must be removed on sync"
    jq -e '[.route.rules[] | select(.domain // [] | any(. == "connectivitycheck.gstatic.com"))] | length == 0' "$is_config_json" >/dev/null || fail "historical whitelist rules must not be emitted"

    # 断言 2：直连节点的受管防护层 + resolve 绑定该节点
    jq -e '[.route.rules[] | select(.action == "resolve" and .server != null) | {strategy, inbound}] == [{"strategy":"prefer_ipv4","inbound":["node-one.json"]}]' "$is_config_json" >/dev/null || fail "resolve must be scoped to node-one"
    jq -e '.route.rules | any(.inbound == ["node-one.json"] and .ip_is_private == true and .action == "reject")' "$is_config_json" >/dev/null || fail "private reject must be scoped to node-one"
    jq -e '.route.rules | any(.inbound == ["node-one.json"] and .rule_set == ["geoip-cn"] and .action == "reject")' "$is_config_json" >/dev/null || fail "geoip-cn reject must be scoped to node-one"
    jq -e '.route.rules | any(.inbound == ["node-one.json"] and .type == "logical" and .action == "reject") | not' "$is_config_json" >/dev/null || fail "logical rule must not put inbound at the top level"
    jq -e '.route.rules | any(.type == "logical" and .action == "reject" and (has("inbound") | not) and any(.rules[]; .inbound == ["node-one.json"]))' "$is_config_json" >/dev/null || fail "@cn exclusion logical reject must be scoped to node-one"
    jq -e '.route.rules | any(.inbound == ["node-one.json"] and .outbound == "direct_v4_pref" and .domain == null and .ip_is_private == null and .rule_set == null)' "$is_config_json" >/dev/null || fail "node-one default route must go to direct_v4_pref"

    # 断言 3：自定义规则与 inbound 兜底完整保留
    jq -e '.route.rules | any(.inbound == ["node-one.json"] and .domain == ["custom.example"] and .action == "route" and .outbound == "direct")' "$is_config_json" >/dev/null || fail "domain-matched custom direct rule must be preserved"
    jq -e '.route.rules | any(.inbound == ["node-one.json"] and .domain == null and .action == "route" and .outbound == "direct")' "$is_config_json" >/dev/null || fail "stale inbound tag must be pruned while the direct fallback survives"
    jq -e '[.route.rules[] | select(.inbound // [] | any(. == "unmanaged-inbound.json"))] | length == 0' "$is_config_json" >/dev/null || fail "stale inbound tag must be removed from every rule"

    # 断言 4：规则顺序：嗅探 -> 用户规则 -> resolve -> 私网/CN/@cn 拦截 -> 默认路由 -> inbound 兜底
    jq -e '
        ([.route.rules[] | .action == "sniff"] | index(true)) as $sniff
        | ([.route.rules[] | .outbound == "netflix-proxy"] | index(true)) as $custom
        | ([.route.rules[] | .inbound == ["node-one.json"] and .domain == ["custom.example"] and .outbound == "direct"] | index(true)) as $custom2
        | ([.route.rules[] | .action == "resolve" and .server == "local"] | index(true)) as $resolve
        | ([.route.rules[] | .ip_is_private == true] | index(true)) as $private
        | ([.route.rules[] | .rule_set == ["geoip-cn"]] | index(true)) as $geoip
        | ([.route.rules[] | .type == "logical"] | index(true)) as $logical
        | ([.route.rules[] | .inbound == ["node-one.json"] and .outbound == "direct_v4_pref" and .domain == null] | index(true)) as $route
        | ([.route.rules[] | .inbound == ["node-one.json"] and .outbound == "direct" and .domain == null] | index(true)) as $fallback
        | $sniff < $custom and $custom < $custom2 and $custom2 < $resolve
          and $resolve < $private and $private < $geoip and $geoip < $logical
          and $logical < $route and $route < $fallback
    ' "$is_config_json" >/dev/null || fail "rule ordering violation when block-cn enabled: $(jq -c '.route.rules' "$is_config_json")"

    # 断言 5：开启屏蔽回国下，直接从直连切换至 SS 出站，防护层随直连节点一起收敛
    change_out=$(printf '5\n%s\n' "$ss_uri" | (change node-one.json outbound) 2>&1)
    [[ $change_out == *"配置已应用"* ]] || fail "change outbound to SS failed while block-cn enabled: $change_out"

    jq -e '.route.rules | any(.inbound == ["node-one.json"] and .outbound == "managed_node_ss_node-one_json" and .domain == null and .ip_is_private == null and .rule_set == null)' "$is_config_json" >/dev/null || fail "node-one default route must route to managed_node_ss_node-one_json"
    jq -e '.outbounds | any(.tag == "managed_node_ss_node-one_json")' "$is_config_json" >/dev/null || fail "SS outbound object must be present in outbounds"
    jq -e '[.route.rules[] | select(.action == "resolve" and .server != null)] | length == 0' "$is_config_json" >/dev/null || fail "no direct managed inbound means no resolve rule"
    jq -e '[.route.rules[] | select(((.inbound // []) + ([.rules[]? | .inbound // empty] | add // [])) | index("node-one.json")) | select(.ip_is_private == true or .rule_set == ["geoip-cn"] or .type == "logical")] | length == 0' "$is_config_json" >/dev/null || fail "proxy outbound node must be excluded from block-cn protection"
    jq -e '.route.rules | any(.inbound == ["node-one.json"] and .domain == ["custom.example"] and .outbound == "direct")' "$is_config_json" >/dev/null || fail "domain-matched custom direct rule must survive the outbound switch"
    jq -e '.route.rules | any(.inbound == ["node-one.json"] and .outbound == "direct" and .domain == null)' "$is_config_json" >/dev/null || fail "direct fallback must survive the outbound switch"

    # 断言 6：SS -> VLESS 仍保持代理透传，防护层不回归
    vless_uri="vless://b831381d-6324-4d53-ad4f-8cda48b30811@127.0.0.1:443?security=none#VLESS-Upstream"
    change_vless_out=$(printf '6\n%s\n' "$vless_uri" | (change node-one.json outbound) 2>&1)
    [[ $change_vless_out == *"配置已应用"* ]] || fail "change outbound to VLESS failed while block-cn enabled: $change_vless_out"
    jq -e '.outbounds | any(.tag == "managed_node_ss_node-one_json") | not' "$is_config_json" >/dev/null || fail "old SS outbound object must be completely removed"
    jq -e '.outbounds | any(.tag == "managed_node_vless_node-one_json")' "$is_config_json" >/dev/null || fail "new VLESS outbound object must be injected"
    jq -e '.route.rules | any(.inbound == ["node-one.json"] and .outbound == "managed_node_vless_node-one_json" and .domain == null)' "$is_config_json" >/dev/null || fail "node-one default route must now route to VLESS"
    jq -e '[.route.rules[] | select(((.inbound // []) + ([.rules[]? | .inbound // empty] | add // [])) | index("node-one.json")) | select(.ip_is_private == true or .rule_set == ["geoip-cn"] or .type == "logical")] | length == 0' "$is_config_json" >/dev/null || fail "VLESS proxy node must also be excluded from block-cn protection"

    # 断言 7：切回直连（V4优先），防护层与 resolve 精准回归
    change_direct_out=$(printf '2\n' | (change node-one.json outbound) 2>&1)
    [[ $change_direct_out == *"配置已应用"* ]] || fail "change outbound back to direct failed while block-cn enabled: $change_direct_out"
    jq -e '.outbounds | any(.tag == "managed_node_vless_node-one_json") | not' "$is_config_json" >/dev/null || fail "old VLESS outbound object must be completely removed"
    jq -e '.route.rules | any(.inbound == ["node-one.json"] and .outbound == "direct_v4_pref" and .domain == null)' "$is_config_json" >/dev/null || fail "default route must route to direct_v4_pref"
    jq -e '[.route.rules[] | select(.action == "resolve" and .server != null) | .inbound] == [["node-one.json"]]' "$is_config_json" >/dev/null || fail "resolve must return for the direct inbound"
    jq -e '.route.rules | any(.inbound == ["node-one.json"] and .ip_is_private == true and .action == "reject")' "$is_config_json" >/dev/null || fail "private reject must return for the direct inbound"

    rm -f "$is_core_dir/.block-cn-enabled" "$is_core_dir/.cn-whitelist.json"
    exit 0
    ;;
block-cn-multi-node-isolation-and-delete)
    mkdir -p "$is_core_dir"
    : >"$is_core_dir/.block-cn-enabled"

    # 节点 A (node-one.json)：直连 V4 优先
    # 节点 B (node-two.json)：SS 出站
    cat >"$is_conf_dir/node-two.json" <<'EOF'
{"inbounds":[{"tag":"node-two.json","type":"shadowsocks","listen":"::","listen_port":23456,"method":"aes-128-gcm","password":"pwd"}]}
EOF
    jq -n '{node_name:"node-b",outbound_mode:"SS 出站",outbound_proxy:{name:"UpstreamB",config:{type:"shadowsocks",server:"198.51.100.1",server_port:8388,method:"aes-128-gcm",password:"pwdB"}}}' >"$is_conf_dir/.quan-meta/node-two.json.meta.json"

    sync_runtime_node_outbound_modes || fail "sync failed"

    # 验证初始状态：节点 A 走 direct_v4_pref 且受防护，节点 B 走 SS 且完全透传
    jq -e '.route.rules | any(.inbound == ["node-one.json"] and .outbound == "direct_v4_pref" and .domain == null)' "$is_config_json" >/dev/null || fail "node A default route must be direct_v4_pref"
    jq -e '.route.rules | any(.inbound == ["node-two.json"] and .outbound == "managed_node_ss_node-two_json" and .domain == null)' "$is_config_json" >/dev/null || fail "node B default route must be its SS outbound"
    jq -e '[.route.rules[] | select(.action == "resolve" and .server != null) | .inbound] == [["node-one.json"]]' "$is_config_json" >/dev/null || fail "only node A may receive resolve"
    jq -e '[.route.rules[] | select(.ip_is_private == true or .rule_set == ["geoip-cn"] or .type == "logical") | ((.inbound // []) + ([.rules[]? | .inbound // empty] | add // []))] | unique == [["node-one.json"]]' "$is_config_json" >/dev/null || fail "block-cn protection must target node A only"
    jq -e '[.route.rules[] | select(((.inbound // []) + ([.rules[]? | .inbound // empty] | add // [])) | index("node-two.json")) | select(.ip_is_private == true or .rule_set == ["geoip-cn"] or .type == "logical")] | length == 0' "$is_config_json" >/dev/null || fail "node B must never receive block-cn protection"

    # 修改节点 A 的出站为 SS（指向不同上游）
    ss_uri_a="ss://$(printf '%s' 'aes-128-gcm:secretA' | base64 | tr -d '\n')@192.0.2.1:8388#UpstreamA"
    change_out=$(printf '5\n%s\n' "$ss_uri_a" | (change node-one.json outbound) 2>&1)
    [[ $change_out == *"配置已应用"* ]] || fail "change node A outbound failed: $change_out"

    # 断言：节点 A 的默认路由更新为 SS A；防护层随直连节点消失；节点 B 保持 SS B 不受影响
    jq -e '.route.rules | any(.inbound == ["node-one.json"] and .outbound == "managed_node_ss_node-one_json" and .domain == null)' "$is_config_json" >/dev/null || fail "node A default route must update to SS A"
    jq -e '.route.rules | any(.inbound == ["node-two.json"] and .outbound == "managed_node_ss_node-two_json" and .domain == null)' "$is_config_json" >/dev/null || fail "node B default route must remain SS B"
    jq -e '[.route.rules[] | select(.action == "resolve" and .server != null)] | length == 0' "$is_config_json" >/dev/null || fail "no direct managed node means no resolve rule"
    jq -e '[.route.rules[] | select(.ip_is_private == true or .rule_set == ["geoip-cn"] or .type == "logical")] | length == 0' "$is_config_json" >/dev/null || fail "no direct managed node means no block-cn protection"

    # 删除节点 B (node-two.json)
    rm -f "$is_conf_dir/node-two.json" "$is_conf_dir/.quan-meta/node-two.json.meta.json"
    sync_runtime_node_outbound_modes || fail "sync after delete node B failed"

    # 断言：节点 B 的专属出站对象与路由被完全清理，不留孤儿配置
    jq -e '.outbounds | any(.tag == "managed_node_ss_node-two_json") | not' "$is_config_json" >/dev/null || fail "node B outbound object must be deleted"
    jq -e '.route.rules | any(.inbound // [] | any(. == "node-two.json")) | not' "$is_config_json" >/dev/null || fail "all node B route rules must be deleted"
    # 节点 A 依然完好
    jq -e '.outbounds | any(.tag == "managed_node_ss_node-one_json")' "$is_config_json" >/dev/null || fail "node A outbound object must remain"
    jq -e '.route.rules | any(.inbound == ["node-one.json"] and .outbound == "managed_node_ss_node-one_json" and .domain == null)' "$is_config_json" >/dev/null || fail "node A default route must remain"

    rm -f "$is_core_dir/.block-cn-enabled" "$is_core_dir/.cn-whitelist.json"
    exit 0
    ;;
block-cn-atomic-switch-rollback)
    mkdir -p "$is_core_dir"
    : >"$is_core_dir/.block-cn-enabled"

    # 初始状态为 node-one 直连
    sync_runtime_node_outbound_modes || fail "initial sync failed"
    jq -e '[.route.rules[] | select(.action == "resolve" and .server != null) | .inbound] == [["node-one.json"]]' "$is_config_json" >/dev/null || fail "initial resolve must be scoped to node-one"

    # 设置 TEST_REJECT_CHECK=1 模拟 sing-box check 失败
    export TEST_REJECT_CHECK=1
    change_fail=$(printf '5\n%s\n' "$ss_uri" | (change node-one.json outbound) 2>&1)
    [[ $? != 0 ]] || fail "change outbound should fail when core check fails"
    [[ $change_fail == *"原配置未改变"* ]] || fail "error message should report unchanged configuration: $change_fail"

    # 校验回滚：原直连元数据、运行配置与防护层完好无损
    jq -e '.outbound_mode == "V4优先"' "$meta_file" >/dev/null || fail "metadata should rollback to V4优先"
    jq -e '.route.rules | any(.inbound == ["node-one.json"] and .outbound == "direct_v4_pref" and .domain == null)' "$is_config_json" >/dev/null || fail "node default route should rollback to direct_v4_pref"
    jq -e '[.route.rules[] | select(.action == "resolve" and .server != null) | .inbound] == [["node-one.json"]]' "$is_config_json" >/dev/null || fail "resolve should rollback to node-one"
    jq -e '.route.rules | any(.inbound == ["node-one.json"] and .ip_is_private == true and .action == "reject")' "$is_config_json" >/dev/null || fail "block-cn protection should rollback to node-one"
    jq -e '.outbounds | any(.tag == "managed_node_ss_node-one_json") | not' "$is_config_json" >/dev/null || fail "SS outbound should not exist in config after rollback"

    export TEST_REJECT_CHECK=0
    rm -f "$is_core_dir/.block-cn-enabled" "$is_core_dir/.cn-whitelist.json"
    exit 0
    ;;
direct-fallback-rule-order)
    cat >"$is_conf_dir/node-two.json" <<'EOF'
{"inbounds":[{"tag":"node-two.json","type":"shadowsocks","listen":"::","listen_port":23456,"method":"aes-128-gcm","password":"pwd"}]}
EOF
    jq -n '{node_name:"node-b",outbound_mode:"SS 出站",outbound_proxy:{name:"UpstreamB",config:{type:"shadowsocks",server:"198.51.100.1",server_port:8388,method:"aes-128-gcm",password:"pwdB"}}}' >"$is_conf_dir/.quan-meta/node-two.json.meta.json"

    cat >"$is_config_json" <<'EOF'
{"dns":{},"route":{"default_domain_resolver":"local","rules":[{"inbound":["node-one.json","unmanaged-inbound.json"],"action":"route","outbound":"direct"},{"inbound":["node-two.json"],"domain":["custom.example"],"action":"route","outbound":"direct"}]},"outbounds":[{"tag":"direct","type":"direct"}]}
EOF

    sync_runtime_node_outbound_modes || fail "sync failed"

    jq -e '.route.rules | any(.inbound == ["node-one.json"] and .outbound == "direct" and .domain == null)' "$is_config_json" >/dev/null || fail "direct fallback must survive stale inbound pruning"
    jq -e '[.route.rules[] | select(.inbound // [] | any(. == "unmanaged-inbound.json"))] | length == 0' "$is_config_json" >/dev/null || fail "stale inbound tag must be pruned"
    jq -e '.route.rules | any(.inbound == ["node-two.json"] and .domain == ["custom.example"] and .outbound == "direct")' "$is_config_json" >/dev/null || fail "custom domain rule after the fallback must be preserved"

    # #95：兜底之后的普通自定义规则必须仍排在对应节点的默认受管出站之前
    jq -e '
        ([.route.rules[] | .inbound == ["node-two.json"] and .domain == ["custom.example"] and .outbound == "direct"] | index(true)) as $custom
        | ([.route.rules[] | .inbound == ["node-two.json"] and .outbound == "managed_node_ss_node-two_json" and .domain == null and .ip_is_private == null and .rule_set == null] | index(true)) as $default
        | $custom != null and $default != null and $custom < $default
    ' "$is_config_json" >/dev/null || fail "custom rule after mixed inbound direct fallback must precede the node default route: $(jq -c '.route.rules' "$is_config_json")"

    # 宽泛 direct 兜底仍必须排在所有受管节点规则之后
    jq -e '
        ([.route.rules[] | .inbound == ["node-two.json"] and .outbound == "managed_node_ss_node-two_json" and .domain == null and .ip_is_private == null and .rule_set == null] | index(true)) as $default
        | ([.route.rules[] | .inbound == ["node-one.json"] and .outbound == "direct" and .domain == null] | index(true)) as $fallback
        | $default != null and $fallback != null and $default < $fallback
    ' "$is_config_json" >/dev/null || fail "mixed inbound direct fallback must remain after managed node routes: $(jq -c '.route.rules' "$is_config_json")"

    exit 0
    ;;
jq-budget)
    real_jq=$(type -P jq)
    [[ $real_jq ]] || fail "real jq binary not found"
    jq_wrap_dir="$case_dir/jq-wrap"
    mkdir -p "$jq_wrap_dir"
    jq_count_file="$case_dir/jq.calls"
    cat >"$jq_wrap_dir/jq" <<JQWRAP
#!/usr/bin/env bash
echo 1 >>"$jq_count_file"
exec "$real_jq" "\$@"
JQWRAP
    chmod +x "$jq_wrap_dir/jq"

    vless_uuid=550e8400-e29b-41d4-a716-446655440000
    ws_budget_uri="vless://${vless_uuid}@ws.example.com:443?type=ws&security=tls&sni=tls.example.com&host=ws.example.com&path=%2Fsocket%3Ftoken%3Da%2526b%26ed%3D16&alpn=h2%2Chttp%2F1.1&fp=none&allowInsecure=1&packetEncoding=xudp#WS-Upstream"
    : >"$jq_count_file"
    PATH="$jq_wrap_dir:$PATH" parse_proxy_uri vless "$ws_budget_uri" || fail "WS VLESS URI should parse in jq-budget"
    ws_jq_calls=$(wc -l <"$jq_count_file")
    (( ws_jq_calls <= 2 )) || fail "VLESS WS URI parsing spawned $ws_jq_calls jq subprocesses (expected <= 2)"
    [[ $outbound_proxy_name == "WS-Upstream" ]] || fail "VLESS WS name mismatch in jq-budget"

    is_core_ver=1.15.0-alpha.13
    pin_zero_base64=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
    pin_text_hex=3031323334353637383961626364656630313233343536373839616263646566
    http_budget_uri="vless://${vless_uuid}@http.example.com:443?type=http&security=tls&path=%2Fapi&host=a.example.com%2Cb.example.com&ech=AA%3D%3D&pcs=${pin_zero_base64},${pin_text_hex}#HTTP-TLS"
    : >"$jq_count_file"
    PATH="$jq_wrap_dir:$PATH" parse_proxy_uri vless "$http_budget_uri" || fail "HTTP VLESS URI with ECH/PCS should parse in jq-budget"
    http_jq_calls=$(wc -l <"$jq_count_file")
    (( http_jq_calls <= 2 )) || fail "VLESS HTTP/ECH/PCS URI parsing spawned $http_jq_calls jq subprocesses (expected <= 2)"
    is_core_ver=1.14.0

    : >"$jq_count_file"
    if PATH="$jq_wrap_dir:$PATH" parse_proxy_uri vless "vless://${vless_uuid}@vless.example.com:443?type=ws&unknown=1"; then
        fail "invalid VLESS URI should be rejected in jq-budget"
    fi
    err_jq_calls=$(wc -l <"$jq_count_file")
    (( err_jq_calls <= 2 )) || fail "invalid VLESS URI spawned $err_jq_calls jq subprocesses (expected <= 2)"

    jq -n '{outbound_mode:"VLESS 出站",outbound_proxy:{name:"Unified",config:{type:"vless",server:"vless.example.com",server_port:443,uuid:"550e8400-e29b-41d4-a716-446655440000"}}}' >"$meta_file"
    : >"$jq_count_file"
    PATH="$jq_wrap_dir:$PATH" outbound_proxy_from_metadata node-one.json "$meta_file" || fail "valid unified metadata should succeed in jq-budget"
    unified_jq_calls=$(wc -l <"$jq_count_file")
    (( unified_jq_calls == 1 )) || fail "unified outbound_proxy_from_metadata spawned $unified_jq_calls jq subprocesses (expected 1)"
    [[ $outbound_proxy_name == "Unified" && -n $outbound_proxy_config_json && -n $outbound_proxy_json ]] || fail "unified metadata outputs missing"

    jq -n '{outbound_mode:"VLESS 出站",outbound_proxy:{name:"Bad",config:{type:"vless",server:"vless.example.com",server_port:443,uuid:""}}}' >"$meta_file"
    : >"$jq_count_file"
    if PATH="$jq_wrap_dir:$PATH" outbound_proxy_from_metadata node-one.json "$meta_file"; then
        fail "invalid unified metadata should fail in VLESS 出站 mode"
    fi
    bad_unified_jq_calls=$(wc -l <"$jq_count_file")
    (( bad_unified_jq_calls == 1 )) || fail "invalid unified outbound_proxy_from_metadata spawned $bad_unified_jq_calls jq subprocesses (expected 1)"

    jq -n '{outbound_mode:"SS 出站",outbound_ss_server:"127.0.0.1",outbound_ss_port:"8388",outbound_ss_method:"aes-128-gcm",outbound_ss_password:"secret",outbound_ss_name:"Legacy"}' >"$meta_file"
    : >"$jq_count_file"
    PATH="$jq_wrap_dir:$PATH" outbound_proxy_from_metadata node-one.json "$meta_file" || fail "valid legacy metadata should succeed in jq-budget"
    legacy_jq_calls=$(wc -l <"$jq_count_file")
    (( legacy_jq_calls == 1 )) || fail "legacy outbound_proxy_from_metadata spawned $legacy_jq_calls jq subprocesses (expected 1)"
    [[ $outbound_proxy_name == "Legacy" && -n $outbound_proxy_config_json && -n $outbound_proxy_json ]] || fail "legacy metadata outputs missing"
    exit 0
    ;;
*)
    fail "unknown test scenario: $TEST_SCENARIO"
    ;;
esac

change_output=$(printf '5\n%s\n' "$ss_uri" | (change node-one.json outbound) 2>&1)
[[ $? == 0 ]] || fail "existing outbound entry should accept SS: $change_output"
[[ $change_output == *"配置已应用"* ]] || fail "successful restart should report applied configuration: $change_output"
[[ $change_output != *"secret"* && $change_output != *"ss://"* ]] || fail "SS credentials must not be echoed"

meta_file="$is_conf_dir/.quan-meta/node-one.json.meta.json"
jq -e '
    .outbound_mode == "SS 出站"
    and .outbound_proxy.name == "Upstream"
    and .outbound_proxy.config.type == "shadowsocks"
    and .outbound_proxy.config.server == "127.0.0.1"
    and .outbound_proxy.config.server_port == 8388
    and (.outbound_proxy.config.server_port | type == "number")
    and .outbound_proxy.config.method == "aes-128-gcm"
    and .outbound_proxy.config.password == "secret"
    and .node_name == "local-node"
    and .entry_addr == "edge.example.com"
    and .custom == "preserve"
    and (has("outbound_ss_server") | not)
' "$meta_file" >/dev/null || fail "SS settings should be saved in the shared proxy cache"

jq -e '
    .outbounds[] | select(.tag == "managed_node_ss_node-one_json")
    | .type == "shadowsocks" and .server == "127.0.0.1"
      and .server_port == 8388 and .password == "secret"
' "$is_config_json" >/dev/null || {
    jq -c '{outbounds:[.outbounds[]? | {tag,type,server,server_port,method}]}' "$is_config_json"
    fail "runtime should contain the selected SS outbound"
}
jq -e '
    .route.rules[0].action == "sniff"
    and .route.rules[0].inbound == ["node-one.json"]
    and .route.rules[1].action == "resolve"
    and .route.rules[2].action == "hijack-dns"
    and .route.rules[3].inbound == ["node-one.json"]
    and .route.rules[3].outbound == "managed_node_ss_node-one_json"
    and .route.rules[4].outbound == "direct"
' "$is_config_json" >/dev/null || fail "proxy route should follow DNS rules and precede existing broad routes"
[[ $(grep -c '^restart ' "$SERVICE_LOG") == 1 ]] || fail "successful application should restart exactly once"
grep -q -- '-c ' "$FAKE_CORE_LOG" || fail "candidate should be completely checked by sing-box"
grep -q -- '-C ' "$FAKE_CORE_LOG" || fail "complete check should include the node config directory"

CASE
}

if [[ ${1:-} ]]; then
    run_core_case "$repo_root/src/core.sh" "$1" || exit 1
    echo "PASS: $1"
    exit 0
fi

run_core_case "$repo_root/src/core.sh" happy || exit 1
for scenario in parser-ss2022 ss-import-encoding ss-import-invalid parser-ss-encoding vless-menu vless-display-escaped-name vless-pcs-hex-compat vless-check-diagnostics vless-http-quic jq-budget reject-check restart-fail-recovered restart-fail-unrecovered inactive-service empty-mainpid legacy-migration legacy-migration-check-fail broken-cache-replace broken-cache-reuse missing-config-success missing-config-check-fail missing-config-restart-fail no-files-restart-fail config-install-failure file-restore-failure multiple-nodes tag-collision direct-switches compatibility-aliases openrc-success openrc-fail-recovered sync-failure-no-restart dns-sync-fail lifecycle-port-migration lifecycle-migration-check-fail lifecycle-migration-restart-fail delete-proxy delete-sync-fail rebuild-preserves-cache lifecycle-protocol-migration new-node-default-outbound legacy-node-upgrade-default-outbound sniff-and-custom-rule-priority-block-cn-off sniff-and-relay-isolation-block-cn-on empty-nodes-sniff-handling block-cn-atomic-outbound-switch block-cn-multi-node-isolation-and-delete block-cn-atomic-switch-rollback direct-fallback-rule-order; do
    echo "[src/core.sh: $scenario]"
    run_core_case "$repo_root/src/core.sh" "$scenario" || exit 1
done
echo "PASS: node proxy outbound application"
