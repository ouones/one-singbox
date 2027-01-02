#!/usr/bin/env bash
set -o pipefail

. "$(dirname "$0")/tests-common.sh"
init_test_env

setup_case() {
    local name=$1
    local case_dir="$workdir/$name"
    local root="$case_dir/root"
    local bin="$case_dir/bin"
    local sh_dir="$root/etc/sing-box/sh"
    local entry="$sh_dir/sing-box.sh"
    local core_dir="$root/etc/sing-box"

    setup_entry_install "$repo_root" "$root" "$bin"

    cat >"$core_dir/bin/sing-box" <<'FAKE_CORE'
#!/usr/bin/env bash
if [[ $1 == version ]]; then
    printf 'sing-box version 1.14.4\n'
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
    if [[ ${FAIL_CHECK:-0} == 1 ]]; then
        printf 'FATAL[0000] decode config: simulated validation failure\n' >&2
        exit 1
    fi
    [[ $config && -f $config ]] || exit 2
    jq -e 'type == "object" and ((.outbounds // []) | type == "array") and ((.route // {}) | type == "object")' "$config" >/dev/null 2>&1 || exit 4
    if [[ $conf_dir ]]; then
        shopt -s nullglob
        for file in "$conf_dir"/*.json; do
            jq -e 'type == "object" and ((.inbounds // []) | type == "array")' "$file" >/dev/null 2>&1 || exit 5
            if jq -e '(.inbounds // []) | any(type == "object" and (.sniff != null or .sniff_override_destination != null or .sniff_timeout != null))' "$file" >/dev/null 2>&1; then
                printf 'FATAL[0000] decode config at %s: legacy inbound fields are deprecated\n' "$file" >&2
                exit 1
            fi
        done
    fi
    exit 0
fi
exit 0
FAKE_CORE
    cat >"$bin/systemctl" <<'FAKE_SYS'
#!/usr/bin/env bash
if [[ $1 == show && $* == *MainPID* ]]; then
    printf '4321\n'
    exit 0
fi
if [[ $1 == is-active ]]; then
    [[ $2 == --quiet ]] && exit 0
    printf 'active\n'
    exit 0
fi
printf '%s\n' "$*" >>"${SERVICE_LOG:?}"
if [[ $1 == restart ]]; then
    count=0
    [[ -f ${RESTART_COUNT_FILE:?} ]] && read -r count <"$RESTART_COUNT_FILE"
    count=$((count + 1))
    printf '%s\n' "$count" >"$RESTART_COUNT_FILE"
    [[ ${FAIL_RESTART:-0} == 1 ]] && exit 1
fi
exit 0
FAKE_SYS
    cat >"$bin/apt-get" <<'FAKE_APT'
#!/usr/bin/env bash
exit 0
FAKE_APT
    cat >"$bin/curl" <<'FAKE_CURL'
#!/usr/bin/env bash
exit 0
FAKE_CURL
    cat >"$bin/wget" <<'FAKE_WGET'
#!/usr/bin/env bash
exit 0
FAKE_WGET
    cat >"$bin/ss" <<'FAKE_SS'
#!/usr/bin/env bash
exit 0
FAKE_SS
    cat >"$bin/sleep" <<'FAKE_SLEEP'
#!/usr/bin/env bash
exit 0
FAKE_SLEEP
    chmod +x "$core_dir/bin/sing-box" "$bin/systemctl" "$bin/apt-get" "$bin/curl" "$bin/wget" "$bin/ss" "$bin/sleep"

    touch "$core_dir/qrcode-dependency-checked" "$core_dir/bin/tls.cer" "$core_dir/bin/tls.key"
    printf '200\n' >"$core_dir/log-limit-mb"

    cat >"$core_dir/config.json" <<'EOF'
{
  "log": {"level": "info"},
  "dns": {},
  "route": {
    "default_domain_resolver": "local",
    "rules": [
      {"action": "route", "outbound": "direct"}
    ]
  },
  "outbounds": [
    {"tag": "direct", "type": "direct"}
  ]
}
EOF
    cat >"$core_dir/conf/node-one.json" <<'EOF'
{"inbounds":[{"tag":"node-one.json","type":"shadowsocks","listen":"::","listen_port":12345,"method":"aes-128-gcm","password":"local-password"}]}
EOF
    printf '%s\n' '{"node_name":"node-one","outbound_mode":"V4优先"}' >"$core_dir/conf/.quan-meta/node-one.json.meta.json"

    : >"$case_dir/service.log"
    : >"$case_dir/restart-count"
}

run_entry() {
    local case_dir=$1
    shift
    local -a extra=()
    while [[ ${1:-} != -- ]]; do
        extra+=("$1")
        shift
    done
    shift
    ENTRY_OUT=$(SERVICE_LOG="$case_dir/service.log" RESTART_COUNT_FILE="$case_dir/restart-count" \
        PATH="$case_dir/bin:$PATH" env "${extra[@]}" \
        bash "$case_dir/root/etc/sing-box/sh/sing-box.sh" "$@" 2>&1)
    ENTRY_RC=$?
}

run_menu() {
    local case_dir=$1 input=$2
    shift 2
    local -a extra=()
    while [[ ${1:-} != -- ]]; do
        extra+=("$1")
        shift
    done
    shift
    ENTRY_OUT=$(printf '%s' "$input" | SERVICE_LOG="$case_dir/service.log" RESTART_COUNT_FILE="$case_dir/restart-count" \
        PATH="$case_dir/bin:$PATH" env "${extra[@]}" \
        bash "$case_dir/root/etc/sing-box/sh/sing-box.sh" "$@" 2>&1)
    ENTRY_RC=$?
}

config_sha() {
    sha256sum "$1/root/etc/sing-box/config.json" | awk '{print $1}'
}

restart_attempts() {
    grep -c '^restart ' "$1/service.log" 2>/dev/null || true
}

reset_service_log() {
    : >"$1/service.log"
    : >"$1/restart-count"
}

assert_enabled_config() {
    local config=$1
    jq -e '[.route.rule_set[]? | select(.tag == "geosite-cn" or .tag == "geoip-cn" or .tag == "geosite-apple@cn" or .tag == "geosite-google@cn" or .tag == "geosite-microsoft@cn")] | length == 5' "$config" >/dev/null ||
        fail "enabled config must contain the five managed @cn rule_sets"
    jq -e '.http_clients | any(.tag == "direct-client")' "$config" >/dev/null ||
        fail "enabled config must contain direct-client http_client"
    jq -e '[.route.rules[] | select(.action == "reject" or .type == "logical")] | length > 0' "$config" >/dev/null ||
        fail "enabled config must contain managed reject rules"
    jq -e '[.route.rules[] | select(.action == "resolve" and .server != null)] | length > 0' "$config" >/dev/null ||
        fail "enabled config must contain managed resolve rules"
}

assert_disabled_config() {
    local config=$1
    jq -e '[.route.rule_set[]? | select(.tag == "geosite-cn" or .tag == "geoip-cn" or .tag == "geosite-apple@cn" or .tag == "geosite-google@cn" or .tag == "geosite-microsoft@cn")] | length == 0' "$config" >/dev/null ||
        fail "disabled config must not contain managed @cn rule_sets"
    jq -e '(.http_clients // []) | any(.tag == "direct-client") | not' "$config" >/dev/null ||
        fail "disabled config must not contain direct-client http_client"
    jq -e '[.route.rules[] | select(.action == "reject" or .type == "logical")] | length == 0' "$config" >/dev/null ||
        fail "disabled config must not contain managed reject rules"
    jq -e '[.route.rules[] | select(.action == "resolve" and .server != null)] | length == 0' "$config" >/dev/null ||
        fail "disabled config must not contain managed resolve rules"
    jq -e '[.route.rules[] | select(.action == "sniff")] | length == 1' "$config" >/dev/null ||
        fail "disabled config must keep the managed sniff rule"
}

hold_lock() {
    local lock=$1
    mkdir -p "$(dirname "$lock")"
    : >"$lock"
    exec 9>"$lock"
    flock -n 9 || fail "test harness could not acquire lock: $lock"
}

release_lock() {
    flock -u 9 2>/dev/null || :
    exec 9>&-
}

assert_status() {
    local case_dir=$1 expected=$2
    run_entry "$case_dir" -- block-cn status
    [[ $ENTRY_RC == 0 ]] || fail "block-cn status failed (rc=$ENTRY_RC): $ENTRY_OUT"
    [[ $ENTRY_OUT == *"屏蔽回国流量: $expected"* ]] || fail "block-cn status should show $expected: $ENTRY_OUT"
}

# 1. Lock busy: CLI disable fails without touching flag/config, 0 restarts, status matches disk.
case_dir="$workdir/lock-disable"
setup_case lock-disable
run_entry "$case_dir" -- block-cn enable
[[ $ENTRY_RC == 0 ]] || fail "lock-disable setup enable failed: $ENTRY_OUT"
reset_service_log "$case_dir"
sha_before=$(config_sha "$case_dir")
flag="$case_dir/root/etc/sing-box/.block-cn-enabled"
hold_lock "$case_dir/root/etc/sing-box/.frontend-state/lock"
run_entry "$case_dir" -- block-cn disable
release_lock
[[ $ENTRY_RC != 0 ]] || fail "lock-disable: disable must fail when lock is held: $ENTRY_OUT"
[[ $ENTRY_OUT == *'其他公共配置操作正在进行'* ]] || fail "lock-disable: missing lock failure message: $ENTRY_OUT"
[[ $ENTRY_OUT != *'屏蔽回国流量: 未启用'* ]] || fail "lock-disable: printed success on lock failure: $ENTRY_OUT"
[[ -f $flag && ! -s $flag ]] || fail "lock-disable: enabled flag must stay byte-identical"
[[ $(config_sha "$case_dir") == "$sha_before" ]] || fail "lock-disable: main config must stay byte-identical"
[[ $(restart_attempts "$case_dir") == 0 ]] || fail "lock-disable: must not restart when lock is held"
assert_status "$case_dir" "已启用"

# 2. Lock busy: CLI enable fails without creating flag or changing config.
case_dir="$workdir/lock-enable"
setup_case lock-enable
sha_before=$(config_sha "$case_dir")
flag="$case_dir/root/etc/sing-box/.block-cn-enabled"
hold_lock "$case_dir/root/etc/sing-box/.frontend-state/lock"
run_entry "$case_dir" -- block-cn enable
release_lock
[[ $ENTRY_RC != 0 ]] || fail "lock-enable: enable must fail when lock is held: $ENTRY_OUT"
[[ $ENTRY_OUT == *'其他公共配置操作正在进行'* ]] || fail "lock-enable: missing lock failure message: $ENTRY_OUT"
[[ $ENTRY_OUT != *'屏蔽回国流量: 已启用'* ]] || fail "lock-enable: printed success on lock failure: $ENTRY_OUT"
[[ ! -e $flag ]] || fail "lock-enable: enabled flag must not be created on lock failure"
[[ $(config_sha "$case_dir") == "$sha_before" ]] || fail "lock-enable: main config must stay byte-identical"
[[ $(restart_attempts "$case_dir") == 0 ]] || fail "lock-enable: must not restart when lock is held"
assert_status "$case_dir" "未启用"

# 3. Lock busy: menu path fails the same way.
case_dir="$workdir/lock-menu"
setup_case lock-menu
run_entry "$case_dir" -- block-cn enable
[[ $ENTRY_RC == 0 ]] || fail "lock-menu setup enable failed: $ENTRY_OUT"
reset_service_log "$case_dir"
sha_before=$(config_sha "$case_dir")
flag="$case_dir/root/etc/sing-box/.block-cn-enabled"
hold_lock "$case_dir/root/etc/sing-box/.frontend-state/lock"
run_menu "$case_dir" $'5\n2\ny\n\n0\n0\n' -- main
release_lock
[[ $ENTRY_OUT == *'其他公共配置操作正在进行'* ]] || fail "lock-menu: missing lock failure message: $ENTRY_OUT"
[[ $ENTRY_OUT != *'已禁用屏蔽回国流量'* ]] || fail "lock-menu: printed success on lock failure: $ENTRY_OUT"
[[ -f $flag && ! -s $flag ]] || fail "lock-menu: enabled flag must stay byte-identical"
[[ $(config_sha "$case_dir") == "$sha_before" ]] || fail "lock-menu: main config must stay byte-identical"
[[ $(restart_attempts "$case_dir") == 0 ]] || fail "lock-menu: must not restart when lock is held"
assert_status "$case_dir" "已启用"

# 4. Config validation failure on enable restores flag/config; migration does not add rules.
case_dir="$workdir/check-fail-enable"
setup_case check-fail-enable
sha_before=$(config_sha "$case_dir")
flag="$case_dir/root/etc/sing-box/.block-cn-enabled"
run_entry "$case_dir" FAIL_CHECK=1 -- block-cn enable
[[ $ENTRY_RC != 0 ]] || fail "check-fail-enable: enable must fail on validation error: $ENTRY_OUT"
[[ $ENTRY_OUT == *'同步运行时路由配置失败'* ]] || fail "check-fail-enable: missing validation failure message: $ENTRY_OUT"
[[ $ENTRY_OUT == *'已恢复原标记和原配置'* ]] || fail "check-fail-enable: missing restore notice: $ENTRY_OUT"
[[ $ENTRY_OUT != *'屏蔽回国流量: 已启用'* ]] || fail "check-fail-enable: printed success on validation failure: $ENTRY_OUT"
[[ ! -e $flag ]] || fail "check-fail-enable: flag must be restored to disabled"
[[ $(config_sha "$case_dir") == "$sha_before" ]] || fail "check-fail-enable: main config must be restored byte-for-byte"
[[ $(restart_attempts "$case_dir") == 0 ]] || fail "check-fail-enable: must not restart on validation failure"
assert_status "$case_dir" "未启用"
run_entry "$case_dir" -- __post-update
[[ $ENTRY_RC == 0 ]] || fail "check-fail-enable: migration after failure should succeed: $ENTRY_OUT"
assert_disabled_config "$case_dir/root/etc/sing-box/config.json"
[[ ! -e $flag ]] || fail "check-fail-enable: migration must keep flag absent"

# 5. Config validation failure on disable restores flag/config; migration keeps rules.
case_dir="$workdir/check-fail-disable"
setup_case check-fail-disable
run_entry "$case_dir" -- block-cn enable
[[ $ENTRY_RC == 0 ]] || fail "check-fail-disable setup enable failed: $ENTRY_OUT"
reset_service_log "$case_dir"
sha_before=$(config_sha "$case_dir")
flag="$case_dir/root/etc/sing-box/.block-cn-enabled"
run_entry "$case_dir" FAIL_CHECK=1 -- block-cn disable
[[ $ENTRY_RC != 0 ]] || fail "check-fail-disable: disable must fail on validation error: $ENTRY_OUT"
[[ $ENTRY_OUT == *'同步运行时路由配置失败'* ]] || fail "check-fail-disable: missing validation failure message: $ENTRY_OUT"
[[ $ENTRY_OUT == *'已恢复原标记和原配置'* ]] || fail "check-fail-disable: missing restore notice: $ENTRY_OUT"
[[ $ENTRY_OUT != *'屏蔽回国流量: 未启用'* ]] || fail "check-fail-disable: printed success on validation failure: $ENTRY_OUT"
[[ -f $flag && ! -s $flag ]] || fail "check-fail-disable: flag must be restored to enabled"
[[ $(config_sha "$case_dir") == "$sha_before" ]] || fail "check-fail-disable: main config must be restored byte-for-byte"
[[ $(restart_attempts "$case_dir") == 0 ]] || fail "check-fail-disable: must not restart on validation failure"
assert_status "$case_dir" "已启用"
run_entry "$case_dir" -- __post-update
[[ $ENTRY_RC == 0 ]] || fail "check-fail-disable: migration after failure should succeed: $ENTRY_OUT"
assert_enabled_config "$case_dir/root/etc/sing-box/config.json"
[[ -f $flag ]] || fail "check-fail-disable: migration must keep flag present"

# 6. Restart failure on enable restores flag/config; migration does not add rules.
case_dir="$workdir/restart-fail-enable"
setup_case restart-fail-enable
sha_before=$(config_sha "$case_dir")
flag="$case_dir/root/etc/sing-box/.block-cn-enabled"
run_entry "$case_dir" FAIL_RESTART=1 -- block-cn enable
[[ $ENTRY_RC != 0 ]] || fail "restart-fail-enable: enable must fail on restart error: $ENTRY_OUT"
[[ $ENTRY_OUT == *'服务重启失败'* ]] || fail "restart-fail-enable: missing restart failure message: $ENTRY_OUT"
[[ $ENTRY_OUT == *'已恢复原标记和原配置'* ]] || fail "restart-fail-enable: missing restore notice: $ENTRY_OUT"
[[ $ENTRY_OUT != *'屏蔽回国流量: 已启用'* ]] || fail "restart-fail-enable: printed success on restart failure: $ENTRY_OUT"
[[ ! -e $flag ]] || fail "restart-fail-enable: flag must be restored to disabled"
[[ $(config_sha "$case_dir") == "$sha_before" ]] || fail "restart-fail-enable: main config must be restored byte-for-byte"
[[ $(restart_attempts "$case_dir") == 1 ]] || fail "restart-fail-enable: expected exactly one restart attempt, got $(restart_attempts "$case_dir")"
assert_status "$case_dir" "未启用"
run_entry "$case_dir" -- __post-update
[[ $ENTRY_RC == 0 ]] || fail "restart-fail-enable: migration after failure should succeed: $ENTRY_OUT"
assert_disabled_config "$case_dir/root/etc/sing-box/config.json"

# 7. Restart failure on disable restores flag/config; migration keeps rules.
case_dir="$workdir/restart-fail-disable"
setup_case restart-fail-disable
run_entry "$case_dir" -- block-cn enable
[[ $ENTRY_RC == 0 ]] || fail "restart-fail-disable setup enable failed: $ENTRY_OUT"
reset_service_log "$case_dir"
sha_before=$(config_sha "$case_dir")
flag="$case_dir/root/etc/sing-box/.block-cn-enabled"
run_entry "$case_dir" FAIL_RESTART=1 -- block-cn disable
[[ $ENTRY_RC != 0 ]] || fail "restart-fail-disable: disable must fail on restart error: $ENTRY_OUT"
[[ $ENTRY_OUT == *'服务重启失败'* ]] || fail "restart-fail-disable: missing restart failure message: $ENTRY_OUT"
[[ $ENTRY_OUT == *'已恢复原标记和原配置'* ]] || fail "restart-fail-disable: missing restore notice: $ENTRY_OUT"
[[ $ENTRY_OUT != *'屏蔽回国流量: 未启用'* ]] || fail "restart-fail-disable: printed success on restart failure: $ENTRY_OUT"
[[ -f $flag && ! -s $flag ]] || fail "restart-fail-disable: flag must be restored to enabled"
[[ $(config_sha "$case_dir") == "$sha_before" ]] || fail "restart-fail-disable: main config must be restored byte-for-byte"
[[ $(restart_attempts "$case_dir") == 1 ]] || fail "restart-fail-disable: expected exactly one restart attempt, got $(restart_attempts "$case_dir")"
assert_status "$case_dir" "已启用"
run_entry "$case_dir" -- __post-update
[[ $ENTRY_RC == 0 ]] || fail "restart-fail-disable: migration after failure should succeed: $ENTRY_OUT"
assert_enabled_config "$case_dir/root/etc/sing-box/config.json"

# 8. Restart failure through the menu path also restores state and reports failure.
case_dir="$workdir/restart-fail-menu"
setup_case restart-fail-menu
sha_before=$(config_sha "$case_dir")
flag="$case_dir/root/etc/sing-box/.block-cn-enabled"
run_menu "$case_dir" $'5\n2\ny\n\n0\n0\n' FAIL_RESTART=1 -- main
[[ $ENTRY_OUT == *'服务重启失败'* ]] || fail "restart-fail-menu: missing restart failure message: $ENTRY_OUT"
[[ $ENTRY_OUT != *'已启用屏蔽回国流量'* ]] || fail "restart-fail-menu: printed success on restart failure: $ENTRY_OUT"
[[ $ENTRY_OUT == *'按回车返回菜单。'* ]] || fail "restart-fail-menu: menu should pause after failure: $ENTRY_OUT"
[[ ! -e $flag ]] || fail "restart-fail-menu: flag must be restored to disabled"
[[ $(config_sha "$case_dir") == "$sha_before" ]] || fail "restart-fail-menu: main config must be restored byte-for-byte"
[[ $(restart_attempts "$case_dir") == 1 ]] || fail "restart-fail-menu: expected exactly one restart attempt"
assert_status "$case_dir" "未启用"

# 9. Success path via CLI: flag/config/restart/status all agree.
case_dir="$workdir/success-cli"
setup_case success-cli
flag="$case_dir/root/etc/sing-box/.block-cn-enabled"
config="$case_dir/root/etc/sing-box/config.json"
run_entry "$case_dir" -- block-cn enable
[[ $ENTRY_RC == 0 ]] || fail "success-cli: enable failed: $ENTRY_OUT"
[[ $ENTRY_OUT == *'屏蔽回国流量: 已启用'* ]] || fail "success-cli: enable output wrong: $ENTRY_OUT"
[[ -f $flag && ! -s $flag ]] || fail "success-cli: enabled flag must exist and stay empty"
assert_enabled_config "$config"
cli_enabled_sha=$(config_sha "$case_dir")
[[ $(restart_attempts "$case_dir") == 1 ]] || fail "success-cli: enable must restart once"
assert_status "$case_dir" "已启用"

reset_service_log "$case_dir"
run_entry "$case_dir" -- block-cn disable
[[ $ENTRY_RC == 0 ]] || fail "success-cli: disable failed: $ENTRY_OUT"
[[ $ENTRY_OUT == *'屏蔽回国流量: 未启用'* ]] || fail "success-cli: disable output wrong: $ENTRY_OUT"
[[ ! -e $flag ]] || fail "success-cli: disabled flag must be removed"
assert_disabled_config "$config"
[[ $(restart_attempts "$case_dir") == 1 ]] || fail "success-cli: disable must restart once"
cli_disabled_sha=$(config_sha "$case_dir")
assert_status "$case_dir" "未启用"

# 10. Success path via menu matches CLI byte-for-byte and restarts once per action.
menu_case="$workdir/success-menu"
setup_case success-menu
run_menu "$menu_case" $'5\n2\ny\n\n0\n0\n' -- main
[[ $ENTRY_OUT == *'已启用屏蔽回国流量'* ]] || fail "success-menu: menu enable output wrong: $ENTRY_OUT"
[[ -f $menu_case/root/etc/sing-box/.block-cn-enabled && ! -s $menu_case/root/etc/sing-box/.block-cn-enabled ]] || fail "success-menu: enabled flag must exist after menu enable"
assert_enabled_config "$menu_case/root/etc/sing-box/config.json"
[[ $(restart_attempts "$menu_case") == 1 ]] || fail "success-menu: menu enable must restart once"
[[ $(config_sha "$menu_case") == "$cli_enabled_sha" ]] || fail "success-menu: menu enable config must match CLI enable byte-for-byte"

reset_service_log "$menu_case"
run_menu "$menu_case" $'5\n2\ny\n\n0\n0\n' -- main
[[ $ENTRY_OUT == *'已禁用屏蔽回国流量'* ]] || fail "success-menu: menu disable output wrong: $ENTRY_OUT"
[[ ! -e $menu_case/root/etc/sing-box/.block-cn-enabled ]] || fail "success-menu: flag must be removed after menu disable"
assert_disabled_config "$menu_case/root/etc/sing-box/config.json"
[[ $(restart_attempts "$menu_case") == 1 ]] || fail "success-menu: menu disable must restart once"
[[ $(config_sha "$menu_case") == "$cli_disabled_sha" ]] || fail "success-menu: menu disable config must match CLI disable byte-for-byte"
assert_status "$menu_case" "未启用"

echo "PASS: tests-block-cn-transaction.sh completed successfully."
