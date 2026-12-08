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
    jq -e 'type == "object" and ((.outbounds // []) | type == "array") and ((.inbounds // []) | type == "array")' "$config" >/dev/null 2>&1 || exit 4
    if jq -e '(.outbounds // []) | any(type == "object" and .tag == "block" and .type == "block")' "$config" >/dev/null 2>&1; then
        printf 'FATAL[0000] decode config at %s: outbounds: outbound type block is deprecated in sing-box 1.14+\n' "$config" >&2
        exit 1
    fi
    if jq -e '(.route.rule_set // []) | any(type == "object" and .download_detour != null)' "$config" >/dev/null 2>&1; then
        printf 'FATAL[0000] decode config at %s: route.rule_set: download_detour is deprecated in sing-box 1.14+, use http_clients instead\n' "$config" >&2
        exit 1
    fi
    if jq -e '
        ((.outbounds // []) | any(.tag == "direct" and .type == "direct" and ((keys - ["tag", "type"]) | length) == 0))
        and (
            ((.route.rule_set // []) as $rs
            | (.http_clients // []) as $hc
            | $rs | any(type == "object" and .type == "remote" and (
                .http_client as $client_tag
                | ($hc | any(.tag == $client_tag and .detour == "direct"))
            )))
        )
    ' "$config" >/dev/null 2>&1; then
        printf 'FATAL[0000] start router: initialize rule-set: detour to an empty direct outbound makes no sense\n' >&2
        exit 1
    fi
    if jq -e '
        (.route.rules // []) | any(
            .type == "logical" and (.mode != "and" and .mode != "or")
        )
    ' "$config" >/dev/null 2>&1; then
        printf 'FATAL[0000] decode config at %s: route.rules: logical rule mode is required\n' "$config" >&2
        exit 1
    fi
    if jq -e '
        (.route.rules // []) | any(
            .type == "logical"
            and ((keys - ["type","mode","rules","invert","action","outbound","server","strategy","method","no_drop"]) | length) > 0
        )
    ' "$config" >/dev/null 2>&1; then
        printf 'FATAL[0000] decode config at %s: route.rules: json: unknown field\n' "$config" >&2
        exit 1
    fi
    if [[ $conf_dir ]]; then
        shopt -s nullglob
        for file in "$conf_dir"/*.json; do
            jq -e 'type == "object" and ((.inbounds // []) | type == "array")' "$file" >/dev/null 2>&1 || exit 5
            if jq -e '(.inbounds // []) | any(type == "object" and (.sniff != null or .sniff_override_destination != null or .sniff_timeout != null))' "$file" >/dev/null 2>&1; then
                printf 'FATAL[0000] decode config at %s: inbounds[0]: legacy inbound fields are deprecated in sing-box 1.11.0 and removed in sing-box 1.13.0\n' "$file" >&2
                exit 1
            fi
        done
    fi
    exit 0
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

cat >"$fake_bin/sleep" <<'FAKE_SLEEP'
#!/usr/bin/env bash
exit 0
FAKE_SLEEP
chmod +x "$fake_bin/sleep"

fail() {
    echo "FAIL: $1"
    exit 1
}

run_test_suite() {
    local core_file=$1
    CORE_FILE="$core_file" FAKE_CORE="$fake_bin/sing-box" PATH="$fake_bin:$PATH" bash <<'CASE'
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
is_systemd=1
export ip=203.0.113.10 is_dont_get_ip=1

mkdir -p "$is_core_dir" "$is_conf_dir/.quan-meta"
export SERVICE_LOG="$case_dir/service.log"
export RESTART_COUNT_FILE="$case_dir/restart-count"
: >"$SERVICE_LOG"
: >"$RESTART_COUNT_FILE"

# 防止菜单测试误触发重装卸载流程
get() {
    if [[ $1 == reinstall ]]; then
        msg "mock reinstall"
        return 0
    fi
    builtin command get "$@" 2>/dev/null || :
}

restart_count() {
    grep -c '^restart ' "$SERVICE_LOG" 2>/dev/null || true
}

reset_service_log() {
    : >"$SERVICE_LOG"
    : >"$RESTART_COUNT_FILE"
}

enabled_rule_sets_jq='[.route.rule_set[]? | select(.tag == "geosite-cn" or .tag == "geoip-cn" or .tag == "geosite-apple@cn" or .tag == "geosite-google@cn" or .tag == "geosite-microsoft@cn")]'

# 1. 基础状态辅助函数与持久化测试
[[ $(type -t block_cn_is_enabled) == function ]] || fail "block_cn_is_enabled function must exist"
[[ $(type -t block_cn_status_text) == function ]] || fail "block_cn_status_text function must exist"
[[ $(type -t block_cn_sync_whitelist) != function ]] || fail "block_cn_sync_whitelist must be retired"
[[ $(type -t block_cn_load_whitelist_rules) != function ]] || fail "block_cn_load_whitelist_rules must be retired"

block_cn_is_enabled && fail "initially block-cn must not be enabled"
[[ $(block_cn_status_text) == "未启用" ]] || fail "initial status text should be '未启用'"

touch "$is_core_dir/.block-cn-enabled"
block_cn_is_enabled || fail "block_cn_is_enabled should return true when flag file exists"
[[ $(block_cn_status_text) == "已启用" ]] || fail "status text should be '已启用' when flag exists"
rm -f "$is_core_dir/.block-cn-enabled"

# 2. 准备基础运行时配置与节点
cat >"$is_config_json" <<'EOF'
{
  "dns": {},
  "route": {
    "default_domain_resolver": "local",
    "rules": [
      { "action": "resolve", "domain": ["example.com"] },
      { "action": "hijack-dns", "protocol": "dns" },
      { "action": "route", "outbound": "direct" }
    ]
  },
  "outbounds": [
    { "tag": "direct", "type": "direct" },
    { "tag": "custom-preserve", "type": "direct" }
  ]
}
EOF

cat >"$is_conf_dir/node-one.json" <<'EOF'
{
  "inbounds": [
    {
      "tag": "node-one.json",
      "type": "shadowsocks",
      "listen": "::",
      "listen_port": 12345,
      "method": "aes-128-gcm",
      "password": "local-password"
    }
  ]
}
EOF

jq -n '{node_name:"node-one",outbound_mode:"V4优先"}' >"$is_conf_dir/.quan-meta/node-one.json.meta.json"

cat >"$is_conf_dir/node-proxy.json" <<'EOF'
{
  "inbounds": [
    {
      "tag": "node-proxy.json",
      "type": "shadowsocks",
      "listen": "::",
      "listen_port": 23456,
      "method": "aes-128-gcm",
      "password": "proxy-password"
    }
  ]
}
EOF

jq -n '{node_name:"proxy-node",outbound_mode:"SS 出站",outbound_proxy:{name:"Upstream",config:{type:"shadowsocks",server:"127.0.0.1",server_port:8388,method:"aes-128-gcm",password:"secret"}}}' >"$is_conf_dir/.quan-meta/node-proxy.json.meta.json"

# 未启用 block-cn 时：常态嗅探 + 节点默认出站路由，无规则集/无阻断/无 resolve
sync_runtime_node_outbound_modes || fail "initial sync_runtime_node_outbound_modes failed"
jq -e '.outbounds | any(.tag == "block") | not' "$is_config_json" >/dev/null || fail "block outbound must not exist when disabled"
jq -e "$enabled_rule_sets_jq | length == 0" "$is_config_json" >/dev/null || fail "managed rule_set must not exist when disabled"
jq -e '.route.rules[0].action == "sniff" and (([.route.rules[0].inbound[]] | sort) == ["node-one.json", "node-proxy.json"])' "$is_config_json" >/dev/null || fail "managed sniff must always be enabled for managed inbounds"
jq -e '.route.rules | any(.action == "reject" or .type == "logical") | not' "$is_config_json" >/dev/null || fail "no managed block rules when disabled"
jq -e '.route.rules | any(.action == "resolve" and .server == "local") | not' "$is_config_json" >/dev/null || fail "no managed resolve rules when disabled"

# 3. CLI status 测试
status_out=$(main block-cn status 2>&1)
[[ $status_out == *"屏蔽回国流量: 未启用"* ]] || fail "CLI block-cn status output wrong: $status_out"

# 4. CLI enable / on 测试
# 预置旧版白名单缓存，启用后必须被静默清理
cat >"$is_core_dir/.cn-whitelist.json" <<'EOF'
{"action":"route","outbound":"direct","domain":["www.apple.com"],"domain_suffix":["download.windowsupdate.com"]}
EOF
reset_service_log
enable_out=$(main block-cn enable 2>&1)
[[ $enable_out == *"屏蔽回国流量: 已启用"* ]] || fail "CLI block-cn enable output wrong: $enable_out"
[[ -f "$is_core_dir/.block-cn-enabled" ]] || fail "flag file .block-cn-enabled must exist after enable"
[[ ! -f "$is_core_dir/.cn-whitelist.json" ]] || fail "legacy whitelist cache must be removed after enable"
[[ $(restart_count) -ge 1 ]] || fail "enable must restart service"

# 5. 校验启用后的运行时配置注入
jq -e '.http_clients | any(.tag == "direct-client" and (keys | sort) == ["tag"])' "$is_config_json" >/dev/null || fail "managed http_clients direct-client must be injected"
jq -e '.outbounds | any(.tag == "block") | not' "$is_config_json" >/dev/null || fail "type: block outbound must NOT exist in modern config"
jq -e '.outbounds | any(.tag == "custom-preserve")' "$is_config_json" >/dev/null || fail "custom outbounds must be preserved"

# A. 官方 @cn 规则集
jq -e "$enabled_rule_sets_jq | length == 5" "$is_config_json" >/dev/null || fail "all five official @cn rule_sets must be injected"
for spec in \
    'geosite-cn|https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-cn.srs' \
    'geoip-cn|https://raw.githubusercontent.com/SagerNet/sing-geoip/rule-set/geoip-cn.srs' \
    'geosite-apple@cn|https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-apple@cn.srs' \
    'geosite-google@cn|https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-google@cn.srs' \
    'geosite-microsoft@cn|https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-microsoft@cn.srs'; do
    tag=${spec%%|*}
    url=${spec#*|}
    jq -e --arg tag "$tag" --arg url "$url" '
        .route.rule_set | any(
            .tag == $tag and .type == "remote" and .format == "binary"
            and .http_client == "direct-client" and .download_detour == null and .url == $url
        )
    ' "$is_config_json" >/dev/null || fail "managed rule_set $tag missing or invalid"
done

# B. 规则顺序：嗅探 -> 用户自定义 -> 直连受管 resolve -> 私网 -> geoip-cn -> @cn 逻辑排除 -> 节点默认出站 -> 兜底
rules_count=$(jq '.route.rules | length' "$is_config_json")
[[ $rules_count -eq 10 ]] || fail "rules count should be 10, got $rules_count: $(jq -c '.route.rules' "$is_config_json")"

jq -e '.route.rules[0].action == "sniff" and (([.route.rules[0].inbound[]] | sort) == ["node-one.json", "node-proxy.json"])' "$is_config_json" >/dev/null || fail "rule 0 should be scoped action sniff"
jq -e '.route.rules[1].action == "resolve" and .route.rules[1].domain == ["example.com"]' "$is_config_json" >/dev/null || fail "rule 1 should be custom resolve"
jq -e '.route.rules[2].action == "hijack-dns"' "$is_config_json" >/dev/null || fail "rule 2 should be custom hijack-dns"
jq -e '.route.rules[3].action == "resolve" and .route.rules[3].server == "local" and .route.rules[3].strategy == "prefer_ipv4" and .route.rules[3].inbound == ["node-one.json"]' "$is_config_json" >/dev/null || fail "rule 3 should be direct-only prefer_ipv4 resolve"
jq -e '.route.rules[4].ip_is_private == true and .route.rules[4].action == "reject" and .route.rules[4].inbound == ["node-one.json"]' "$is_config_json" >/dev/null || fail "rule 4 should be direct-only private IP reject"
jq -e '.route.rules[5].rule_set == ["geoip-cn"] and .route.rules[5].action == "reject" and .route.rules[5].inbound == ["node-one.json"]' "$is_config_json" >/dev/null || fail "rule 5 should be direct-only geoip-cn reject"
jq -e '
    .route.rules[6].type == "logical"
    and .route.rules[6].mode == "and"
    and .route.rules[6].action == "reject"
    and (.route.rules[6] | has("inbound") | not)
    and (.route.rules[6].rules | length) == 3
    and .route.rules[6].rules[0].inbound == ["node-one.json"]
    and .route.rules[6].rules[1].rule_set == ["geosite-cn"]
    and .route.rules[6].rules[2].rule_set == ["geosite-apple@cn", "geosite-google@cn", "geosite-microsoft@cn"]
    and .route.rules[6].rules[2].invert == true
' "$is_config_json" >/dev/null || fail "rule 6 should be @cn logical exclusion reject: $(jq -c '.route.rules[6]' "$is_config_json")"
jq -e '.route.rules[7].inbound == ["node-one.json"] and .route.rules[7].outbound == "direct_v4_pref" and .route.rules[7].action == "route"' "$is_config_json" >/dev/null || fail "rule 7 should be node-one default direct rule"
jq -e '.route.rules[8].inbound == ["node-proxy.json"] and .route.rules[8].outbound == "managed_node_ss_node-proxy_json" and .route.rules[8].action == "route"' "$is_config_json" >/dev/null || fail "rule 8 should be node-proxy default proxy rule"
jq -e '.route.rules[9].outbound == "direct"' "$is_config_json" >/dev/null || fail "rule 9 should be fallback direct rule"

# 代理出站节点不参与本机 resolve 与 block-cn 拦截
jq -e '
    [.route.rules[] | select(.action == "resolve" or .action == "reject" or .type == "logical")
     | select(((.inbound // []) + ([.rules[]? | .inbound // empty] | add // [])) | index("node-proxy.json"))] | length == 0
' "$is_config_json" >/dev/null || fail "proxy outbound inbounds must never be scoped by managed resolve/block rules"
# 严禁任何无 inbound 限制的全局阻断规则（logical 规则的 inbound 位于嵌套 rules 内）
jq -e '[.route.rules[] | select(.action == "reject" and .type != "logical" and ((.inbound // []) | length == 0))] | length == 0' "$is_config_json" >/dev/null || fail "must never generate global block rules without inbound scope"
# 本机 DNS 兜底：local 解析器已注入
jq -e '.dns.servers | any(.tag == "local" and .type == "local")' "$is_config_json" >/dev/null || fail "local DNS resolver must be injected as fallback"

# C. 幂等性与防重复堆叠测试
sync_runtime_node_outbound_modes || fail "re-syncing failed"
[[ $(jq '.route.rules | length' "$is_config_json") == "$rules_count" ]] || fail "re-syncing must not duplicate rules"
[[ $(jq "[.http_clients[]? | select(.tag == \"direct-client\")] | length" "$is_config_json") == 1 ]] || fail "direct-client http_client must not duplicate"
[[ $(jq "$enabled_rule_sets_jq | length" "$is_config_json") == 5 ]] || fail "managed rule_sets must not duplicate"
jq -e '.outbounds | any(.tag == "block") | not' "$is_config_json" >/dev/null || fail "block outbound must NOT exist"

# 6. 入站嗅探 (sniff) 检查
jq -e '.route.rules | any(.action == "sniff")' "$is_config_json" >/dev/null || fail "route action sniff must be enabled"
jq -e '(.inbounds[0].sniff == null) and (.inbounds[0].sniff_override_destination == null)' "$is_conf_dir/node-one.json" >/dev/null || fail "node-one.json must NOT contain legacy inbound sniff fields"
jq -e '(.inbounds[0].sniff == null) and (.inbounds[0].sniff_override_destination == null)' "$is_conf_dir/node-proxy.json" >/dev/null || fail "node-proxy.json must NOT contain legacy inbound sniff fields"

jq '.inbounds[0].sniff = true | .inbounds[0].sniff_override_destination = true' "$is_conf_dir/node-one.json" >"$is_conf_dir/node-one.json.tmp" && mv -f "$is_conf_dir/node-one.json.tmp" "$is_conf_dir/node-one.json"
block_cn_clean_all_legacy_inbounds "$is_conf_dir" || fail "block_cn_clean_all_legacy_inbounds failed"
jq -e '(.inbounds[0].sniff == null) and (.inbounds[0].sniff_override_destination == null)' "$is_conf_dir/node-one.json" >/dev/null || fail "legacy inbound fields must be cleaned up by migration"

# 7. CLI disable / off 测试
reset_service_log
disable_out=$(main block-cn disable 2>&1)
[[ $disable_out == *"屏蔽回国流量: 未启用"* ]] || fail "CLI block-cn disable output wrong: $disable_out"
[[ ! -f "$is_core_dir/.block-cn-enabled" ]] || fail "flag file .block-cn-enabled must be removed after disable"
[[ $(restart_count) -ge 1 ]] || fail "disable must restart service"
[[ ! -f "$is_core_dir/.cn-whitelist.json" ]] || fail "legacy whitelist cache must stay removed after disable"

jq -e '(.http_clients // []) | any(.tag == "direct-client") | not' "$is_config_json" >/dev/null || fail "direct-client must be removed after disable"
jq -e '.outbounds | any(.tag == "block") | not' "$is_config_json" >/dev/null || fail "block outbound must be removed after disable"
jq -e "$enabled_rule_sets_jq | length == 0" "$is_config_json" >/dev/null || fail "all managed rule_sets must be removed after disable"
jq -e '.route.rules | any(.action == "reject" or .type == "logical") | not' "$is_config_json" >/dev/null || fail "managed reject rules must be removed after disable"
jq -e '.route.rules | any(.action == "resolve" and .server == "local") | not' "$is_config_json" >/dev/null || fail "managed resolve rules must be removed after disable"
jq -e '.route.rules | any(.domain // [] | any(. == "connectivitycheck.gstatic.com")) | not' "$is_config_json" >/dev/null || fail "no legacy whitelist rules may remain"
jq -e '.outbounds | any(.tag == "custom-preserve")' "$is_config_json" >/dev/null || fail "custom outbounds must be preserved after disable"

# 禁用后受管嗅探依旧保留且作用于全部受管入站
jq -e '(.route.rules // []) | any(.action == "sniff" and (([.inbound[]] | sort) == ["node-one.json", "node-proxy.json"]))' "$is_config_json" >/dev/null || fail "sniff rule should remain active and scoped after disable"
jq -e '(.inbounds[0].sniff == null) and (.inbounds[0].sniff_override_destination == null)' "$is_conf_dir/node-one.json" >/dev/null || fail "node-one.json must remain clean without legacy fields"

# 7.1 同步时静默清理旧白名单缓存（不存在不报错）
cat >"$is_core_dir/.cn-whitelist.json" <<'EOF'
{"action":"route","outbound":"direct","domain":["www.apple.com"]}
EOF
sync_runtime_node_outbound_modes || fail "sync with legacy whitelist cache failed"
[[ ! -f "$is_core_dir/.cn-whitelist.json" ]] || fail "sync must silently remove legacy whitelist cache"
sync_runtime_node_outbound_modes || fail "sync without legacy whitelist cache must not fail"

# 7.2 用户显式引用 direct-client 时关闭不回滚该 http_client
main block-cn on 2>&1 >/dev/null
jq '.route.rule_set += [{"tag":"custom-cn","type":"remote","format":"binary","url":"https://example.com/custom.srs","http_client":"direct-client"}]' "$is_config_json" >"$is_config_json.tmp" && mv -f "$is_config_json.tmp" "$is_config_json"
sync_runtime_node_outbound_modes || fail "sync with custom direct-client reference failed"
main block-cn off 2>&1 >/dev/null
jq -e '.http_clients | any(.tag == "direct-client")' "$is_config_json" >/dev/null || fail "direct-client must be kept while a custom rule_set still references it"
jq -e '.route.rule_set | any(.tag == "custom-cn" and .http_client == "direct-client")' "$is_config_json" >/dev/null || fail "custom rule_set must be preserved"
jq '.route.rule_set = [.route.rule_set[] | select(.tag != "custom-cn")]' "$is_config_json" >"$is_config_json.tmp" && mv -f "$is_config_json.tmp" "$is_config_json"
sync_runtime_node_outbound_modes || fail "sync after removing custom direct-client reference failed"
jq -e '(.http_clients // []) | any(.tag == "direct-client") | not' "$is_config_json" >/dev/null || fail "unreferenced direct-client must be removed"

# 8. CLI toggle 测试
reset_service_log
toggle_out1=$(main block-cn toggle 2>&1)
[[ $toggle_out1 == *"屏蔽回国流量: 已启用"* ]] || fail "toggle from disabled should enable: $toggle_out1"
[[ -f "$is_core_dir/.block-cn-enabled" ]] || fail "flag file should exist after toggle to enable"

reset_service_log
toggle_out2=$(main block-cn 2>&1)
[[ $toggle_out2 == *"屏蔽回国流量: 未启用"* ]] || fail "toggle without args from enabled should disable: $toggle_out2"
[[ ! -f "$is_core_dir/.block-cn-enabled" ]] || fail "flag file should not exist after toggle to disable"

# 9. 新增节点入站自动纳入嗅探与按策略分组的 resolve
main block-cn on 2>&1 >/dev/null
[[ -f "$is_core_dir/.block-cn-enabled" ]] || fail "flag file must exist"
cat >"$is_conf_dir/node-new.json" <<'EOF'
{
  "inbounds": [
    {
      "tag": "node-new.json",
      "type": "vless",
      "listen": "::",
      "listen_port": 34567
    }
  ]
}
EOF
jq -n '{node_name:"new-node",outbound_mode:"V6优先"}' >"$is_conf_dir/.quan-meta/node-new.json.meta.json"
block_cn_clean_legacy_inbounds "$is_conf_dir/node-new.json"
jq -e '(.inbounds[0].sniff == null) and (.inbounds[0].sniff_override_destination == null)' "$is_conf_dir/node-new.json" >/dev/null || fail "new node must NOT have legacy sniff fields"
sync_runtime_node_outbound_modes || fail "sync after adding node failed"
jq -e '([.route.rules[0].inbound[]] | sort) == ["node-new.json", "node-one.json", "node-proxy.json"]' "$is_config_json" >/dev/null || fail "sniff must include the new managed inbound"
jq -e '
    [.route.rules[] | select(.action == "resolve" and .server != null)]
    | map({strategy, inbound}) == [
        {strategy: "prefer_ipv4", inbound: ["node-one.json"]},
        {strategy: "prefer_ipv6", inbound: ["node-new.json"]}
      ]
' "$is_config_json" >/dev/null || fail "resolve rules must be grouped by node strategy in fixed order: $(jq -c '[.route.rules[] | select(.action == "resolve")]' "$is_config_json")"
jq -e '
    [.route.rules[] | select(.ip_is_private == true or .action == "reject") | ((.inbound // []) + ([.rules[]? | .inbound // empty] | add // []))[]]
    | unique | sort == ["node-new.json", "node-one.json"]
' "$is_config_json" >/dev/null || fail "block rules must be scoped to all direct managed inbounds"

# 9.1 四种直连策略分组与同策略入站合并
cat >"$is_conf_dir/node-v4-extra.json" <<'EOF'
{"inbounds":[{"tag":"node-v4-extra.json","type":"shadowsocks","listen":"::","listen_port":34568,"method":"aes-128-gcm","password":"p"}]}
EOF
jq -n '{node_name:"v4-extra",outbound_mode:"V4优先"}' >"$is_conf_dir/.quan-meta/node-v4-extra.json.meta.json"
cat >"$is_conf_dir/node-v4-only.json" <<'EOF'
{"inbounds":[{"tag":"node-v4-only.json","type":"shadowsocks","listen":"::","listen_port":34569,"method":"aes-128-gcm","password":"p"}]}
EOF
jq -n '{node_name:"v4-only",outbound_mode:"仅V4"}' >"$is_conf_dir/.quan-meta/node-v4-only.json.meta.json"
cat >"$is_conf_dir/node-v6-only.json" <<'EOF'
{"inbounds":[{"tag":"node-v6-only.json","type":"shadowsocks","listen":"::","listen_port":34570,"method":"aes-128-gcm","password":"p"}]}
EOF
jq -n '{node_name:"v6-only",outbound_mode:"仅V6"}' >"$is_conf_dir/.quan-meta/node-v6-only.json.meta.json"
sync_runtime_node_outbound_modes || fail "sync with four strategy groups failed"
jq -e '
    [.route.rules[] | select(.action == "resolve" and .server != null)]
    | map({strategy, inbound}) == [
        {strategy: "prefer_ipv4", inbound: ["node-one.json", "node-v4-extra.json"]},
        {strategy: "prefer_ipv6", inbound: ["node-new.json"]},
        {strategy: "ipv4_only", inbound: ["node-v4-only.json"]},
        {strategy: "ipv6_only", inbound: ["node-v6-only.json"]}
      ]
' "$is_config_json" >/dev/null || fail "resolve groups must merge same-strategy inbounds and keep fixed order: $(jq -c '[.route.rules[] | select(.action == "resolve")]' "$is_config_json")"
jq -e '
    [.route.rules[] | select(.ip_is_private == true or .action == "reject") | ((.inbound // []) + ([.rules[]? | .inbound // empty] | add // []))[]]
    | unique | sort == ["node-new.json", "node-one.json", "node-v4-extra.json", "node-v4-only.json", "node-v6-only.json"]
' "$is_config_json" >/dev/null || fail "block rules must cover every direct managed inbound"
jq -e '.outbounds | any(.tag == "direct_v4_pref" and .domain_resolver.strategy == "prefer_ipv4")' "$is_config_json" >/dev/null || fail "direct outbound strategy metadata missing"
rm -f "$is_conf_dir/node-v4-extra.json" "$is_conf_dir/node-v4-only.json" "$is_conf_dir/node-v6-only.json" \
    "$is_conf_dir/.quan-meta/node-v4-extra.json.meta.json" "$is_conf_dir/.quan-meta/node-v4-only.json.meta.json" "$is_conf_dir/.quan-meta/node-v6-only.json.meta.json"
sync_runtime_node_outbound_modes || fail "sync after removing strategy test nodes failed"

# 9.2 节点删旧增新（改名/改端口）时旧受管 sniff 必须被替换而非残留重复
sniff_dir="$case_dir/sniff-replace"
sniff_source="$case_dir/sniff-source.json"
sniff_out1="$case_dir/sniff-out1.json"
sniff_out2="$case_dir/sniff-out2.json"
mkdir -p "$sniff_dir/.quan-meta"
jq -n '{dns:{},route:{rules:[]},inbounds:[{tag:"manual-in",type:"mixed",listen:"127.0.0.1",listen_port:1080}],outbounds:[{tag:"direct",type:"direct"}]}' >"$sniff_source"
jq -n '{inbounds:[{tag:"node-a.json",type:"shadowsocks",listen:"::",listen_port:40001,method:"aes-128-gcm",password:"p"}]}' >"$sniff_dir/node-a.json"
jq -n '{inbounds:[{tag:"node-b.json",type:"shadowsocks",listen:"::",listen_port:40002,method:"aes-128-gcm",password:"p"}]}' >"$sniff_dir/node-b.json"
jq -n '{outbound_mode:"V4优先"}' >"$sniff_dir/.quan-meta/node-a.json.meta.json"
jq -n '{outbound_mode:"V4优先"}' >"$sniff_dir/.quan-meta/node-b.json.meta.json"
render_runtime_node_outbound_modes "$sniff_source" "$sniff_out1" "" "" "$sniff_dir" || fail "initial sniff replacement render failed"
jq -e '[.route.rules[] | select(.action == "sniff")] | length == 1 and .[0].inbound == ["node-a.json","node-b.json"]' "$sniff_out1" >/dev/null || fail "initial managed sniff must cover node-a and node-b"
jq '.route.rules += [{action:"sniff",inbound:["manual-in"]}]' "$sniff_out1" >"$sniff_out1.tmp" && mv -f "$sniff_out1.tmp" "$sniff_out1"
rm -f "$sniff_dir/node-b.json" "$sniff_dir/.quan-meta/node-b.json.meta.json"
jq -n '{inbounds:[{tag:"node-c.json",type:"shadowsocks",listen:"::",listen_port:40003,method:"aes-128-gcm",password:"p"}]}' >"$sniff_dir/node-c.json"
jq -n '{outbound_mode:"V4优先"}' >"$sniff_dir/.quan-meta/node-c.json.meta.json"
render_runtime_node_outbound_modes "$sniff_out1" "$sniff_out2" "" "" "$sniff_dir" || fail "sniff replacement after node rotation failed"
jq -e '[.route.rules[] | select(.action == "sniff") | .inbound] | sort == [["manual-in"],["node-a.json","node-c.json"]]' "$sniff_out2" >/dev/null || fail "stale managed sniff must be replaced while user sniff survives: $(jq -c '[.route.rules[] | select(.action == "sniff")]' "$sniff_out2")"
rm -rf "$sniff_dir" "$sniff_source" "$sniff_out1" "$sniff_out2"

# 10. 保留自定义 rule_set 测试
jq '.route.rule_set += [{"tag":"custom-ads","type":"remote","format":"binary","url":"https://example.com/ads.srs"}]' "$is_config_json" >"$is_config_json.tmp" && mv -f "$is_config_json.tmp" "$is_config_json"
sync_runtime_node_outbound_modes || fail "sync with custom rule_set failed"
jq -e '.route.rule_set | any(.tag == "custom-ads")' "$is_config_json" >/dev/null || fail "custom rule_set must be preserved while block-cn enabled"
jq -e '.route.rule_set | any(.tag == "geosite-cn")' "$is_config_json" >/dev/null || fail "geosite-cn must still exist alongside custom rule_set"

main block-cn off 2>&1 >/dev/null
[[ ! -f "$is_core_dir/.block-cn-enabled" ]] || fail "flag file should not exist after off"
jq -e '.route.rule_set | any(.tag == "custom-ads")' "$is_config_json" >/dev/null || fail "custom rule_set must be preserved after block-cn disabled"
jq -e "$enabled_rule_sets_jq | length == 0" "$is_config_json" >/dev/null || fail "managed rule_sets must be removed"

# 10.1 历史宽泛白名单规则清理边界 + 用户自定义规则保护
main block-cn on 2>&1 >/dev/null
jq '.route.rules = [
      {action:"route",outbound:"direct",inbound:["node-one.json"],domain:["www.apple.com","connectivitycheck.gstatic.com"],domain_suffix:["download.windowsupdate.com"]},
      {action:"route",outbound:"direct",inbound:["node-one.json"],domain:["www.apple.com","user-keep.example"]},
      {action:"route",outbound:"custom-preserve",inbound:["node-one.json"],domain:["www.apple.com"]},
      {action:"route",outbound:"managed_node_ss_node-proxy_json",domain_suffix:["dl.delivery.mp.microsoft.com"]},
      {action:"route",outbound:"direct",domain:["user-custom.direct.lan"]},
      {domain_suffix:["ad-analytics.custom.lan"],action:"reject"},
      {action:"route",outbound:"direct",inbound:["node-one.json"],domain_suffix:["apple.com","cdn-apple.com","google.com","microsoft.com"]},
      {outbound:"managed_node_ss_node-proxy_json",domain_suffix:["gstatic.com","googleapis.com","pki.goog","windowsupdate.com"]},
      {outbound:"direct",domain_suffix:".microsoft.com"},
      {outbound:"direct",domain:".google.com"},
      {action:"route",outbound:"custom-preserve",inbound:["node-one.json"],domain_suffix:["apple.com","cdn-apple.com"]},
      {action:"route",outbound:"direct",domain:["apple.com","my-app.example"]}
    ] + .route.rules' "$is_config_json" >"$is_config_json.tmp" && mv -f "$is_config_json.tmp" "$is_config_json"
sync_runtime_node_outbound_modes || fail "sync with legacy whitelist rules failed"
jq -e '[.route.rules[] | select(.domain // [] | any(. == "connectivitycheck.gstatic.com"))] | length == 0' "$is_config_json" >/dev/null || fail "historical whitelist rule must be purged"
jq -e '[.route.rules[] | select(.domain_suffix // [] | any(. == "download.windowsupdate.com"))] | length == 0' "$is_config_json" >/dev/null || fail "historical whitelist suffix rule must be purged"
jq -e '[.route.rules[] | select(.domain_suffix == ["apple.com","cdn-apple.com","google.com","microsoft.com"])] | length == 0' "$is_config_json" >/dev/null || fail "broad historical apple/google/microsoft suffix rule must be purged"
jq -e '[.route.rules[] | select((.domain_suffix // []) | (if type == "array" then . else [.] end) | any(. == "gstatic.com" or . == "googleapis.com" or . == "pki.goog" or . == "windowsupdate.com"))] | length == 0' "$is_config_json" >/dev/null || fail "broad historical suffix rule on managed outbound must be purged"
jq -e '[.route.rules[] | select(.domain_suffix == ".microsoft.com")] | length == 0' "$is_config_json" >/dev/null || fail "single-string suffix with leading dot must be normalized and purged"
jq -e '[.route.rules[] | select(.domain == ".google.com")] | length == 0' "$is_config_json" >/dev/null || fail "single-string domain with leading dot must be normalized and purged"
jq -e '[.route.rules[] | select(.outbound == "custom-preserve" and .domain_suffix == ["apple.com","cdn-apple.com"])] | length == 1' "$is_config_json" >/dev/null || fail "historical suffix on a custom outbound must be preserved"
jq -e '[.route.rules[] | select(.outbound == "direct" and .domain == ["apple.com","my-app.example"])] | length == 1' "$is_config_json" >/dev/null || fail "mixed user/historical suffix rule must be preserved"
jq -e '[.route.rules[] | select(.rule_set == null and .domain == ["www.apple.com","user-keep.example"])] | length == 1' "$is_config_json" >/dev/null || fail "mixed user/historical domain rule must be preserved"
jq -e '[.route.rules[] | select(.outbound == "custom-preserve" and .domain == ["www.apple.com"])] | length == 1' "$is_config_json" >/dev/null || fail "historical domain routed to a special outbound must be preserved"
jq -e '.route.rules | any(.domain == ["user-custom.direct.lan"] and .outbound == "direct")' "$is_config_json" >/dev/null || fail "user custom direct rule must be preserved"
jq -e '.route.rules | any(.domain_suffix == ["ad-analytics.custom.lan"] and .action == "reject")' "$is_config_json" >/dev/null || fail "user custom reject rule must be preserved"
jq -e '
    [.route.rules[] | if (.domain // [] | index("user-custom.direct.lan")) then "user"
                     elif (.action == "resolve" and .server == "local") then "resolve"
                     elif .type == "logical" then "logical"
                     else empty end]
    | (index("user") != null and index("resolve") != null and index("logical") != null
       and index("user") < index("resolve") and index("resolve") < index("logical"))
' "$is_config_json" >/dev/null || fail "rule order must be: user custom -> managed resolve -> @cn logical reject"

# 10.2 僵尸入站规则清理边界（受管节点 + 端口转发 + 主配置手写入站）
main relay add 10088 198.51.100.1 20088 >/dev/null 2>&1 || fail "relay add 10088 failed"
jq '.inbounds += [{"tag":"manual-in","type":"mixed","listen":"127.0.0.1","listen_port":1080}]' "$is_config_json" >"$is_config_json.tmp" && mv -f "$is_config_json.tmp" "$is_config_json"
jq '.route.rules = [
      {action:"route",outbound:"custom-preserve",inbound:["node-one.json","ghost-in.json"]},
      {action:"route",outbound:"custom-preserve",inbound:["ghost-only.json"]},
      {action:"route",outbound:"custom-preserve",inbound:["relay-10088.json"]},
      {action:"route",outbound:"custom-preserve",inbound:["manual-in"]}
    ] + .route.rules' "$is_config_json" >"$is_config_json.tmp" && mv -f "$is_config_json.tmp" "$is_config_json"
sync_runtime_node_outbound_modes || fail "sync with zombie inbound rules failed"
jq -e '
    any(.route.rules[]; .outbound == "custom-preserve" and .inbound == ["node-one.json"] and .domain == null)
' "$is_config_json" >/dev/null || fail "partially stale inbound list must be pruned to active tags: $(jq -c '[.route.rules[] | select(.outbound == "custom-preserve")]' "$is_config_json")"
jq -e '[.route.rules[] | select(.inbound == ["ghost-only.json"])] | length == 0' "$is_config_json" >/dev/null || fail "rule with only stale inbound tags must be removed"
jq -e '[.route.rules[] | select(.inbound == ["relay-10088.json"])] | length == 1' "$is_config_json" >/dev/null || fail "relay inbound must be treated as active"
jq -e '[.route.rules[] | select(.inbound == ["manual-in"])] | length == 1' "$is_config_json" >/dev/null || fail "main config hand-written inbound must be treated as active"
jq '.route.rules = [.route.rules[] | select(.outbound != "custom-preserve")] | .inbounds = [.inbounds[] | select(.tag != "manual-in")]' "$is_config_json" >"$is_config_json.tmp" && mv -f "$is_config_json.tmp" "$is_config_json"
main relay del 10088 >/dev/null 2>&1 || rm -f "$is_conf_dir/relay-10088.json"

# 11. 在启用状态下执行 create config.json 重建配置
main block-cn on 2>&1 >/dev/null
create config.json >/dev/null 2>&1
jq -e '.http_clients | any(.tag == "direct-client")' "$is_config_json" >/dev/null || fail "create config.json should retain direct-client when enabled"
jq -e '.outbounds | any(.tag == "block") | not' "$is_config_json" >/dev/null || fail "create config.json should NOT retain type: block outbound"
jq -e '.route.rule_set | any(.tag == "geosite-cn" and .http_client == "direct-client")' "$is_config_json" >/dev/null || fail "create config.json should retain geosite-cn when enabled"
jq -e '.route.rules | any(.ip_is_private == true and .action == "reject" and .outbound == null)' "$is_config_json" >/dev/null || fail "create config.json should retain private IP reject rule when enabled"
jq -e '.route.rules[0].action == "sniff"' "$is_config_json" >/dev/null || fail "create config.json should retain route action sniff when enabled"
jq -e '.route.rules | any(.type == "logical" and .action == "reject")' "$is_config_json" >/dev/null || fail "create config.json should retain logical @cn exclusion rule"

# 12. 自定义 DNS 不被污染，resolve 使用用户解析器
jq '.dns.servers = [{"tag":"custom-dns","type":"udp","server":"1.1.1.1"}] | .route.default_domain_resolver = "custom-dns"' "$is_config_json" >"$is_config_json.tmp" && mv -f "$is_config_json.tmp" "$is_config_json"
sync_runtime_node_outbound_modes || fail "sync with custom DNS failed"
jq -e '.dns.servers == [{"tag":"custom-dns","type":"udp","server":"1.1.1.1"}]' "$is_config_json" >/dev/null || fail "custom DNS servers must not be polluted"
jq -e '[.route.rules[] | select(.action == "resolve" and .server == "custom-dns")] | length > 0' "$is_config_json" >/dev/null || fail "managed resolve must use the configured resolver"
jq -e '.outbounds | any(.tag == "direct_v4_pref" and .domain_resolver.server == "custom-dns")' "$is_config_json" >/dev/null || fail "direct outbound resolver must follow configured resolver"
main block-cn off 2>&1 >/dev/null
jq -e '.dns.servers == [{"tag":"custom-dns","type":"udp","server":"1.1.1.1"}]' "$is_config_json" >/dev/null || fail "custom DNS must remain untouched after disable"
jq '.dns.servers = [] | .route.default_domain_resolver = "local"' "$is_config_json" >"$is_config_json.tmp" && mv -f "$is_config_json.tmp" "$is_config_json"
main block-cn on 2>&1 >/dev/null
jq -e '.dns.servers | any(.tag == "local" and .type == "local")' "$is_config_json" >/dev/null || fail "local fallback DNS must be injected when no custom DNS is configured"
main block-cn off 2>&1 >/dev/null
jq -e '.dns.servers | any(.tag == "local" and .type == "local")' "$is_config_json" >/dev/null || fail "local resolver referenced by direct outbounds must remain valid after disable"

# 13. system_tools_menu 交互仿真测试 (Issue #73)
main block-cn off 2>&1 >/dev/null
[[ ! -f "$is_core_dir/.block-cn-enabled" ]] || fail "ensure block-cn disabled initially"

menu_in=$'4\ny\n\n4\ny\n\n0\n'
menu_out=$(printf '%s' "$menu_in" | system_tools_menu 2>&1)
[[ $menu_out == *"屏蔽回国流量 (未启用)"* ]] || fail "menu should show '屏蔽回国流量 (未启用)': $menu_out"
[[ $menu_out == *"已启用屏蔽回国流量"* ]] || fail "menu output should contain '已启用屏蔽回国流量': $menu_out"
[[ $menu_out == *"屏蔽回国流量 (已启用)"* ]] || fail "menu should dynamically show '屏蔽回国流量 (已启用)': $menu_out"
[[ $menu_out == *"已禁用屏蔽回国流量"* ]] || fail "menu output should contain '已禁用屏蔽回国流量': $menu_out"
block_cn_is_enabled && fail "block-cn should be disabled after toggling back"

reset_service_log
printf '4\ny\n\n0\n' | system_tools_menu 2>&1 >/dev/null
block_cn_is_enabled || fail "block-cn should be enabled after menu toggle"
[[ -f "$is_core_dir/.block-cn-enabled" ]] || fail "flag file should exist after menu toggle to enable"
[[ $(restart_count) -ge 1 ]] || fail "menu toggle to enable must restart service"
jq -e '.http_clients | any(.tag == "direct-client")' "$is_config_json" >/dev/null || fail "direct-client must exist after menu enable"
jq -e '.route.rule_set | any(.tag == "geosite-cn")' "$is_config_json" >/dev/null || fail "geosite-cn must exist after menu enable"

reset_service_log
printf '4\ny\n\n0\n' | system_tools_menu 2>&1 >/dev/null
block_cn_is_enabled && fail "block-cn should be disabled after second menu toggle"
[[ ! -f "$is_core_dir/.block-cn-enabled" ]] || fail "flag file must be removed after menu toggle to disable"
[[ $(restart_count) -ge 1 ]] || fail "menu toggle to disable must restart service"
jq -e '(.http_clients // []) | any(.tag == "direct-client") | not' "$is_config_json" >/dev/null || fail "direct-client must be removed after menu disable"

# 14. 节点全生命周期联动与无损保留测试 (Issue #73)
main block-cn on 2>&1 >/dev/null
block_cn_is_enabled || fail "block-cn must be enabled for lifecycle test"

cat >"$is_conf_dir/node-lifecycle.json" <<'EOF'
{
  "inbounds": [
    {
      "tag": "node-lifecycle.json",
      "type": "shadowsocks",
      "listen": "::",
      "listen_port": 45678,
      "method": "aes-128-gcm",
      "password": "pass-lifecycle"
    }
  ]
}
EOF
jq -n '{node_name:"lifecycle-node",outbound_mode:"V6优先"}' >"$is_conf_dir/.quan-meta/node-lifecycle.json.meta.json"
block_cn_clean_legacy_inbounds "$is_conf_dir/node-lifecycle.json"
jq -e '(.inbounds[0].sniff == null) and (.inbounds[0].sniff_override_destination == null)' "$is_conf_dir/node-lifecycle.json" >/dev/null || fail "lifecycle node inbound must not have legacy sniff fields"
sync_runtime_node_outbound_modes || fail "sync_runtime_node_outbound_modes failed after adding node"
jq -e '[.route.rules[] | select(.action == "resolve" and .strategy == "prefer_ipv6" and (.inbound | index("node-lifecycle.json")))] | length == 1' "$is_config_json" >/dev/null || fail "new direct node must join prefer_ipv6 resolve group"
jq -e '[.route.rules[] | select(.action == "resolve" and .server != null and (.inbound | index("node-proxy.json")))] | length == 0' "$is_config_json" >/dev/null || fail "proxy node must stay out of resolve groups"
jq -e '.route.rules | any(.ip_is_private == true and .action == "reject" and (.inbound | index("node-lifecycle.json")))' "$is_config_json" >/dev/null || fail "new direct node must be covered by block rules"
jq -e '.route.rules | any(.type == "logical" and any(.rules[]; (.inbound // []) | index("node-lifecycle.json")))' "$is_config_json" >/dev/null || fail "new direct node must be covered by logical @cn exclusion"
jq -e '.route.rules | any(.inbound == ["node-lifecycle.json"] and .outbound == "direct_v6_pref")' "$is_config_json" >/dev/null || fail "new node route not found"

apply_node_outbound_mode_unlocked "node-lifecycle.json" "仅V4" || fail "apply_node_outbound_mode_unlocked failed"
jq -e '.route.rules | any(.inbound == ["node-lifecycle.json"] and .outbound == "direct_v4_only")' "$is_config_json" >/dev/null || fail "node route not updated to direct_v4_only"
jq -e '[.route.rules[] | select(.action == "resolve" and .strategy == "ipv4_only" and (.inbound | index("node-lifecycle.json")))] | length == 1' "$is_config_json" >/dev/null || fail "node strategy change must move it into ipv4_only resolve group"
jq -e '[.route.rules[] | select(.action == "resolve" and .strategy == "prefer_ipv6" and (.inbound | index("node-lifecycle.json")))] | length == 0' "$is_config_json" >/dev/null || fail "old resolve group must drop the node"
jq -e '.route.rules | any(.ip_is_private == true and .action == "reject" and (.inbound | index("node-lifecycle.json")))' "$is_config_json" >/dev/null || fail "block scope lost after mode change"

node_lifecycle_renamed_json=$(jq '.inbounds[0].tag = "node-lifecycle-renamed.json" | .inbounds[0].listen_port = 56789' "$is_conf_dir/node-lifecycle.json")
apply_node_config_lifecycle replace "node-lifecycle.json" "node-lifecycle-renamed.json" "$node_lifecycle_renamed_json" || fail "apply_node_config_lifecycle replace failed"
jq -e '(.inbounds[0].sniff == null) and (.inbounds[0].sniff_override_destination == null)' "$is_conf_dir/node-lifecycle-renamed.json" >/dev/null || fail "renamed node must not have legacy sniffing fields"
jq -e '[.route.rules[] | select(.action == "resolve" and (.inbound | index("node-lifecycle-renamed.json")))] | length == 1' "$is_config_json" >/dev/null || fail "renamed node must stay in resolve groups"
jq -e '[.route.rules[] | select(.inbound == ["node-lifecycle.json"])] | length == 0' "$is_config_json" >/dev/null || fail "stale inbound tag must be pruned after rename"
jq -e '.route.rules | any(.type == "logical" and any(.rules[]; (.inbound // []) | index("node-lifecycle-renamed.json")))' "$is_config_json" >/dev/null || fail "renamed node must stay in logical rule scope"

apply_node_config_lifecycle delete "node-lifecycle-renamed.json" || fail "apply_node_config_lifecycle delete failed"
[[ ! -f "$is_conf_dir/node-lifecycle-renamed.json" ]] || fail "deleted node file should not exist"
jq -e '[.route.rules[] | select((.inbound // []) | index("node-lifecycle-renamed.json"))] | length == 0' "$is_config_json" >/dev/null || fail "deleted node inbound must be pruned from all rules"
jq -e '[.route.rules[] | select(.action == "resolve" and .strategy == "ipv4_only")] | length == 0' "$is_config_json" >/dev/null || fail "empty resolve group must not be generated after node deletion"

# 15. 中转节点（Relay）完全隔离
main relay add 10088 198.51.100.1 20088 >/dev/null 2>&1 || fail "relay add 10088 failed"
jq -e '
  .inbounds[0].tag == "relay-10088.json"
  and .inbounds[0].sniff == null
  and .inbounds[0].sniff_override_destination == null
' "$is_conf_dir/relay-10088.json" >/dev/null || fail "new relay node inbound must not have legacy sniffing fields"
jq -n '{inbounds:[{tag:"relay-10089.json",type:"direct",listen:"::",listen_port:10089,override_address:"198.51.100.2",override_port:20089,sniff:true,sniff_override_destination:true}]}' >"$is_conf_dir/relay-10089.json"
block_cn_clean_all_legacy_inbounds "$is_conf_dir" || fail "block_cn_clean_all_legacy_inbounds failed"
jq -e '
  .inbounds[0].tag == "relay-10089.json"
  and .inbounds[0].sniff == null
  and .inbounds[0].sniff_override_destination == null
' "$is_conf_dir/relay-10089.json" >/dev/null || fail "existing relay node legacy sniffing must be cleaned"
sync_runtime_node_outbound_modes || fail "sync with relay nodes failed"
jq -e '[.route.rules[] | select((.inbound // []) | any(. == "relay-10088.json" or . == "relay-10089.json"))] | length == 0' "$is_config_json" >/dev/null || fail "relay inbounds must never be sniffed/resolved/blocked"
rm -f "$is_conf_dir/relay-10088.json" "$is_conf_dir/relay-10089.json"

# 15.1 纯代理出站节点环境：无 resolve、无 block-cn 拦截，仅嗅探与透传
proxy_only_dir="$case_dir/proxy-only"
mkdir -p "$proxy_only_dir/.quan-meta"
jq -n '{inbounds:[{tag:"proxy-only.json",type:"shadowsocks",listen:"::",listen_port:30001,method:"aes-128-gcm",password:"p"}]}' >"$proxy_only_dir/proxy-only.json"
proxy_only_out="$case_dir/proxy-only-out.json"
jq -n '{node_name:"proxy-only",outbound_mode:"SS 出站",outbound_proxy:{name:"Up",config:{type:"shadowsocks",server:"127.0.0.1",server_port:8388,method:"aes-128-gcm",password:"s"}}}' >"$proxy_only_dir/.quan-meta/proxy-only.json.meta.json"
render_runtime_node_outbound_modes "$is_config_json" "$proxy_only_out" "$proxy_only_dir/proxy-only.json" "$proxy_only_dir/.quan-meta/proxy-only.json.meta.json" "$proxy_only_dir" || fail "proxy-only render failed"
jq -e '.route.rules | any(.action == "sniff" and .inbound == ["proxy-only.json"])' "$proxy_only_out" >/dev/null || fail "proxy-only environment must keep scoped sniff"
jq -e '.route.rules | any(.action == "reject" or .type == "logical" or (.action == "resolve" and .server != null)) | not' "$proxy_only_out" >/dev/null || fail "proxy-only environment must not generate resolve or block rules"
jq -e '.route.rules | any(.inbound == ["proxy-only.json"] and .action == "route" and (.outbound | startswith("managed_node_ss_")))' "$proxy_only_out" >/dev/null || fail "proxy-only node must be routed to its managed proxy outbound"
jq -e '.outbounds | any(.tag == "direct_v4_pref") | not' "$proxy_only_out" >/dev/null || fail "proxy-only environment must not inject managed direct outbounds"
rm -rf "$proxy_only_dir" "$proxy_only_out"

# 16. 默认 final 兜底路由断言
sync_runtime_node_outbound_modes || fail "sync failed for default final assertion"
jq -e '.route.final == "direct"' "$is_config_json" >/dev/null || fail "route.final must default to direct"

jq '.route.final = "custom-final"' "$is_config_json" >"$is_config_json.tmp" && mv -f "$is_config_json.tmp" "$is_config_json"
sync_runtime_node_outbound_modes || fail "sync failed with custom route.final"
jq -e '.route.final == "custom-final"' "$is_config_json" >/dev/null || fail "custom route.final must be preserved"
jq 'del(.route.final)' "$is_config_json" >"$is_config_json.tmp" && mv -f "$is_config_json.tmp" "$is_config_json"
sync_runtime_node_outbound_modes || fail "sync failed after resetting route.final"
jq -e '.route.final == "direct"' "$is_config_json" >/dev/null || fail "route.final must fall back to direct"

# 17. 纯中转环境（无受管节点）且开启 block-cn 时，绝无受管私网/CN阻断规则
jq '.route.rules = [{domain_suffix:["relay-keep.example"],action:"reject"}] + .route.rules | del(.route.default_domain_resolver)' "$is_config_json" >"$is_config_json.tmp" && mv -f "$is_config_json.tmp" "$is_config_json"
(
    empty_nodes_dir="$case_dir/empty_nodes"
    mkdir -p "$empty_nodes_dir"
    jq -n '{inbounds:[{tag:"relay-20000.json",type:"direct",listen:"::",listen_port:20000,override_address:"198.51.100.99",override_port:20000}]}' >"$empty_nodes_dir/relay-20000.json"
    render_runtime_node_outbound_modes "$is_config_json" "$case_dir/test-empty-managed.json" "" "" "$empty_nodes_dir" || exit 1
    jq -e '.route.rules | any(.ip_is_private == true or .rule_set == ["geoip-cn"] or .type == "logical") | not' "$case_dir/test-empty-managed.json" >/dev/null || exit 2
    jq -e '.route.rules | any(.action == "sniff") | not' "$case_dir/test-empty-managed.json" >/dev/null || exit 3
    jq -e '.route.rules | any(.domain_suffix == ["relay-keep.example"] and .action == "reject")' "$case_dir/test-empty-managed.json" >/dev/null || exit 4
    jq -e '.route.final == "direct" and (.outbounds | any(.tag | startswith("direct_")) | not)' "$case_dir/test-empty-managed.json" >/dev/null || exit 5
    jq -e '(.dns.servers // []) | any(.tag == "local") | not' "$case_dir/test-empty-managed.json" >/dev/null || exit 6
    rm -rf "$empty_nodes_dir" "$case_dir/test-empty-managed.json"
) || fail "pure relay environment must not generate any managed reject/resolve/sniff rules when block-cn enabled"

# 18. 生产代码无 mock 测试域名泄漏断言
if grep -E '(cached-marker|cached-suffix|user-keep\.example|ad-analytics\.custom\.lan)' "$CORE_FILE" >/dev/null 2>&1; then
  fail "production file $CORE_FILE must not leak mock test domains"
fi

# 19. Spec 审查回归测试 (Issue #75)
load() {
    if [[ $1 == download.sh ]]; then
        download() { :; }
        return 0
    fi
    . "$is_sh_dir/src/$1"
}
download() { :; }
cat >"$is_conf_dir/invalid-broken.json" <<'EOF'
{ "inbounds": "invalid_array_expected" }
EOF
reset_service_log
restart_before=$(restart_count)
update_fail_out=$(update core 1.15.0 2>&1 || true)
restart_after=$(restart_count)
rm -f "$is_conf_dir/invalid-broken.json"
[[ $restart_after -eq $restart_before ]] || fail "update core must NOT restart service when config validation fails: $update_fail_out"

assert_update_restarts_once() {
    local target=$1 version=$2 service=$3 output="$case_dir/update-${1}-success.out"
    reset_service_log
    update "$target" "$version" >"$output" 2>&1 || fail "update $target success path failed"
    wait
    [[ $(restart_count) -eq 1 ]] || fail "update $target must restart service once after successful update"
    [[ $(<"$SERVICE_LOG") == "restart $service" ]] || fail "update $target restarted the wrong service: $(<"$SERVICE_LOG")"
    [[ $(grep -Fc '更新成功' "$output") -eq 1 ]] || fail "update $target must report success exactly once"
}

assert_update_restarts_once core 1.15.0 "$is_core"
is_caddy=1
is_caddy_ver=v2.7.6
assert_update_restarts_once caddy 2.8.0 caddy
unset is_caddy is_caddy_ver

# 20. 全局自愈式一次性迁移 (Seam 2: __post-update)
cat >"$is_conf_dir/unmigrated-node.json" <<'EOF'
{
  "inbounds": [
    {
      "tag": "unmigrated-node.json",
      "type": "shadowsocks",
      "listen": "::",
      "listen_port": 39999,
      "method": "aes-128-gcm",
      "password": "pass",
      "sniff": true,
      "sniff_override_destination": true
    }
  ]
}
EOF
printf '{"domain":["cached-marker.infra.example"]}\n' >"$is_core_dir/.cn-whitelist.json"
main __post-update 2>&1 >/dev/null
jq -e '(.inbounds[0].sniff == null) and (.inbounds[0].sniff_override_destination == null)' "$is_conf_dir/unmigrated-node.json" >/dev/null || fail "post-update migration must clean legacy inbound sniff fields"
[[ ! -e "$is_core_dir/.cn-whitelist.json" ]] || fail "post-update migration must delete the legacy cn whitelist cache"
rm -f "$is_conf_dir/unmigrated-node.json"

# 21. Standards 审查回归测试：验证废弃旧别名退役
for fn in block_cn_inject_inbounds_sniffing_json block_cn_ensure_inbounds_sniffing block_cn_ensure_all_nodes_sniffing block_cn_load_whitelist_rules block_cn_sync_whitelist; do
  if declare -F "$fn" >/dev/null 2>&1; then
    fail "deprecated legacy function $fn must be retired"
  fi
done

# 22. sing-box 1.14+ 现代内核语法专项测试 (Ticket #77)
main block-cn on 2>&1 >/dev/null
jq '.http_clients += [{"tag":"custom-http-client","detour":"direct"}]' "$is_config_json" >"$is_config_json.tmp" && mv -f "$is_config_json.tmp" "$is_config_json"
sync_runtime_node_outbound_modes || fail "sync with custom http_client failed"
jq -e '.http_clients | any(.tag == "custom-http-client" and .detour == "direct")' "$is_config_json" >/dev/null || fail "custom http_client must be preserved when enabled"
jq -e '.http_clients | any(.tag == "direct-client" and (keys | sort) == ["tag"])' "$is_config_json" >/dev/null || fail "managed direct-client must be present alongside custom http_client"

main block-cn off 2>&1 >/dev/null
jq -e '.http_clients | any(.tag == "custom-http-client" and .detour == "direct")' "$is_config_json" >/dev/null || fail "custom http_client must be preserved after block-cn disabled"
jq -e '(.http_clients // []) | any(.tag == "direct-client") | not' "$is_config_json" >/dev/null || fail "managed direct-client must be removed after disable"

# 22.1 历史老配置升级自愈：清理废弃的 type: "block" 出站和旧版 block 路由规则
main block-cn on 2>&1 >/dev/null
jq '.outbounds += [{"tag":"block","type":"block"}] | .route.rules += [{"rule_set":["geosite-cn","geoip-cn"],"outbound":"block"}]' "$is_config_json" >"$is_config_json.tmp" && mv -f "$is_config_json.tmp" "$is_config_json"
sync_runtime_node_outbound_modes || fail "sync failed on legacy config cleanup"
jq -e '.outbounds | any(.tag == "block") | not' "$is_config_json" >/dev/null || fail "legacy block outbound must be cleaned up"
jq -e '.route.rules | any(.outbound == "block") | not' "$is_config_json" >/dev/null || fail "legacy outbound: block rules must be migrated"
jq -e '.route.rules | any(.rule_set == ["geoip-cn"] and .action == "reject")' "$is_config_json" >/dev/null || fail "migrated rule must use action: reject and geoip-cn"
jq -e '.route.rules | any(.type == "logical" and .action == "reject")' "$is_config_json" >/dev/null || fail "logical @cn reject rule must exist"

# 23. 若系统安装了真实 sing-box 二进制，对最终运行时配置执行真实 sing-box check 验证
"$FAKE_CORE" check -c "$is_config_json" -C "$is_conf_dir" || fail "mock sing-box check failed on final config"
real_core=
for b in /etc/sing-box/bin/sing-box /usr/local/bin/sing-box /usr/bin/sing-box; do
    if [[ -x $b ]]; then real_core=$b; break; fi
done
if [[ $real_core ]]; then
    real_check_out=$("$real_core" check -c "$is_config_json" -C "$is_conf_dir" 2>&1) || fail "real sing-box check failed ($real_core): $real_check_out"
    [[ $real_check_out != *"deprecated"* && $real_check_out != *"WARN"* ]] || fail "real sing-box check output should not contain deprecation warnings: $real_check_out"
fi

invalid_detour_conf="$case_dir/invalid-detour.json"
cat >"$invalid_detour_conf" <<'EOF'
{
  "outbounds": [{"tag": "direct", "type": "direct"}],
  "route": {
    "rule_set": [{
      "tag": "geosite-cn",
      "type": "remote",
      "format": "binary",
      "http_client": "direct-client",
      "url": "https://example.com/geosite.srs"
    }]
  },
  "http_clients": [{"tag": "direct-client", "detour": "direct"}]
}
EOF
invalid_check_out=$("$FAKE_CORE" check -c "$invalid_detour_conf" 2>&1 || true)
[[ $invalid_check_out == *"detour to an empty direct outbound makes no sense"* ]] || fail "mock sing-box must reject empty direct detour, got: $invalid_check_out"

if [[ $real_core ]]; then
    startup_out=$(timeout 3s "$real_core" run -c "$is_config_json" 2>&1 || true)
    [[ $startup_out != *"detour to an empty direct outbound makes no sense"* ]] || fail "real sing-box startup failed with invalid detour: $startup_out"
fi

main block-cn off 2>&1 >/dev/null
echo "PASS: all block-cn tests passed for $CORE_FILE"
CASE
}

run_test_suite "$repo_root/src/core.sh" || fail "test suite failed for src/core.sh"

echo "PASS: tests-block-cn.sh completed successfully."
