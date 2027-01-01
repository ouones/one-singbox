#!/usr/bin/env bash
set -o pipefail

. "$(dirname "$0")/tests-common.sh"
init_test_env

setup_entry_fixture() {
    local name=$1 with_caddy=${2:-0}
    local case_dir="$workdir/$name"
    local root="$case_dir/root"
    local sh_dir="$root/etc/sing-box/sh"
    local entry="$sh_dir/sing-box.sh"

    setup_entry_install "$repo_root" "$root" "$case_dir/bin"

    cat >"$root/etc/sing-box/bin/sing-box" <<'FAKE_CORE'
#!/usr/bin/env bash
case $1 in
version) printf 'sing-box version 1.14.4\n' ;;
check) exit 0 ;;
esac
exit 0
FAKE_CORE
    cat >"$case_dir/bin/apt-get" <<'FAKE_APT'
#!/usr/bin/env bash
exit 0
FAKE_APT
    cat >"$case_dir/bin/systemctl" <<'FAKE_SYS'
#!/usr/bin/env bash
if [[ $1 == show && $* == *caddy.service* ]]; then
    if [[ ${WITH_CADDY:-0} == 1 ]]; then
        printf 'loaded\n'
    else
        printf 'not-found\n'
    fi
    exit 0
fi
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
    if [[ -z ${FAIL_UNIT:-} || ${2:-} == "$FAIL_UNIT" ]]; then
        exit 1
    fi
fi
exit 0
FAKE_SYS
    cat >"$case_dir/bin/curl" <<'FAKE_CURL'
#!/usr/bin/env bash
out=
while (($#)); do
    case $1 in
    -o) out=$2; shift 2 ;;
    *) shift ;;
    esac
done
if [[ $out ]]; then
    printf '[{"domain_suffix":["example.org"]}]\n' >"$out"
fi
exit 0
FAKE_CURL
    cat >"$case_dir/bin/wget" <<'FAKE_WGET'
#!/usr/bin/env bash
if [[ $* == *cdn-cgi/trace* ]]; then
    printf 'ip=203.0.113.10\n'
elif [[ $* == *dns-query* ]]; then
    printf '{"Answer":[{"data":"203.0.113.10"}]}\n'
fi
exit 0
FAKE_WGET
    cat >"$case_dir/bin/ss" <<'FAKE_SS'
#!/usr/bin/env bash
exit 0
FAKE_SS
    cat >"$case_dir/bin/sleep" <<'FAKE_SLEEP'
#!/usr/bin/env bash
exit 0
FAKE_SLEEP

    chmod +x "$root/etc/sing-box/bin/sing-box" "$case_dir/bin/apt-get" "$case_dir/bin/systemctl" \
        "$case_dir/bin/curl" "$case_dir/bin/wget" "$case_dir/bin/ss" "$case_dir/bin/sleep"
    touch "$root/etc/sing-box/qrcode-dependency-checked" "$root/etc/sing-box/bin/tls.cer" "$root/etc/sing-box/bin/tls.key"
    printf '200\n' >"$root/etc/sing-box/log-limit-mb"
    printf '{"log":{"level":"info"},"dns":{},"route":{"rules":[]},"outbounds":[{"tag":"direct","type":"direct"}]}\n' >"$root/etc/sing-box/config.json"

    if [[ $with_caddy == 1 ]]; then
        mkdir -p "$root/etc/caddy/one-singbox" "$root/etc/caddy/sites"
        printf '{\n  admin off\n  http_port 80\n  https_port 443\n}\n' >"$root/etc/caddy/Caddyfile"
        cat >"$case_dir/bin/caddy" <<'FAKE_CADDY'
#!/usr/bin/env bash
printf 'v2.7.6\n'
FAKE_CADDY
        cat >"$case_dir/bin/pgrep" <<'FAKE_PGREP'
#!/usr/bin/env bash
printf '12345\n'
FAKE_PGREP
        chmod +x "$case_dir/bin/caddy" "$case_dir/bin/pgrep"
    fi

    printf '%s\n' "$case_dir"
}

assert_cli_restart_failure() {
    local name=$1 with_caddy=$2 fail_unit=$3 forbidden_text=$4
    shift 4
    local case_dir entry service_log out rc config_before
    case_dir=$(setup_entry_fixture "$name" "$with_caddy")
    entry="$case_dir/root/etc/sing-box/sh/sing-box.sh"
    service_log="$case_dir/service.log"
    : >"$service_log"
    config_before=$(sha256sum "$case_dir/root/etc/sing-box/config.json")

    if [[ $name == relay-del ]]; then
        printf '%s\n' '{"inbounds":[{"tag":"relay-12000.json","type":"direct","listen":"::","listen_port":12000,"override_address":"203.0.113.10","override_port":20000}]}' >"$case_dir/root/etc/sing-box/conf/relay-12000.json"
    elif [[ $name == dd-node ]]; then
        printf '%s\n' '{"inbounds":[{"tag":"Shadowsocks-21001.json","type":"shadowsocks","listen":"::","listen_port":21001,"method":"aes-128-gcm","password":"secret"}]}' >"$case_dir/root/etc/sing-box/conf/Shadowsocks-21001.json"
    fi

    out=$(WITH_CADDY="$with_caddy" FAIL_UNIT="$fail_unit" SERVICE_LOG="$service_log" PATH="$case_dir/bin:$PATH" bash "$entry" "$@" 2>&1)
    rc=$?
    [[ $rc != 0 ]] || fail "$name: expected non-zero exit when $fail_unit restart fails, got rc=0 output=$out"
    [[ $out == *'服务重启失败'* || $out == *'节点变更重启失败'* ]] || fail "$name: missing restart failure feedback: $out"
    if [[ -n $forbidden_text ]]; then
        [[ $out != *"$forbidden_text"* ]] || fail "$name: printed misleading success '$forbidden_text' on restart failure: $out"
    fi
    grep -Fq "restart $fail_unit" "$service_log" || fail "$name: restart $fail_unit was not attempted: $(cat "$service_log")"
    if [[ $name == node-add ]]; then
        [[ ! -e "$case_dir/root/etc/sing-box/conf/Shadowsocks-21001.json" ]] || fail "$name: failed add left node config behind"
        [[ ! -e "$case_dir/root/etc/sing-box/conf/.quan-meta/Shadowsocks-21001.json.meta.json" ]] || fail "$name: failed add left node metadata behind"
        [[ $(sha256sum "$case_dir/root/etc/sing-box/config.json") == "$config_before" ]] || fail "$name: failed add changed the runtime config"
    fi
}

# 1. Critical write paths via sing-box.sh CLI
assert_cli_restart_failure log-info 0 sing-box '已更新 Log 设定为' log info
assert_cli_restart_failure dns-set 0 sing-box '已更新 DNS 为' dns set 1.1.1.1
assert_cli_restart_failure relay-add 0 sing-box '端口转发配置添加成功' relay add 12000 203.0.113.10 20000
assert_cli_restart_failure relay-del 0 sing-box '已删除端口转发配置:' relay delete 12000
assert_cli_restart_failure node-add 0 sing-box '' add ss 21001 secret aes-128-gcm
assert_cli_restart_failure dd-node 0 sing-box '已删除:' dd Shadowsocks-21001.json
assert_cli_restart_failure block-cn 0 sing-box '' block-cn enable
assert_cli_restart_failure fix-caddyfile 1 caddy 'fix 完成' fix-caddyfile

# 2. Interactive menu write path surfaces restart failure before returning to menu
menu_case=$(setup_entry_fixture menu-dns 0)
menu_entry="$menu_case/root/etc/sing-box/sh/sing-box.sh"
menu_log="$menu_case/service.log"
: >"$menu_log"
menu_out=$(printf '5\n1\n1\ny\n\n0\n0\n' | FAIL_UNIT=sing-box SERVICE_LOG="$menu_log" PATH="$menu_case/bin:$PATH" bash "$menu_entry" 2>&1)
menu_rc=$?
[[ $menu_rc == 0 ]] || fail "menu-dns: parent menu should resume cleanly after pause (rc=$menu_rc): $menu_out"
[[ $menu_out == *'服务重启失败'* ]] || fail "menu-dns: interactive DNS write did not surface restart failure: $menu_out"
[[ $menu_out != *'已更新 DNS 为'* ]] || fail "menu-dns: printed success despite restart failure: $menu_out"
[[ $menu_out == *'按回车返回菜单。'* ]] || fail "menu-dns: did not pause for user to read restart failure: $menu_out"

# 3. is_dont_auto_exit=1 failure paths must return non-zero without fallthrough or lock leaks
dd_empty_case=$(setup_entry_fixture dd-empty 0)
dd_empty_log="$dd_empty_case/service.log"
: >"$dd_empty_log"
dd_empty_out=$(
    SERVICE_LOG="$dd_empty_log" PATH="$dd_empty_case/bin:$PATH" bash -c '
        source "$1"
        is_dont_auto_exit=1
        main dd
    ' _ "$dd_empty_case/root/etc/sing-box/sh/src/core.sh" 2>&1
)
dd_empty_rc=$?
[[ $dd_empty_rc != 0 ]] || fail "main dd without args with is_dont_auto_exit=1 unexpectedly returned 0: $dd_empty_out"
[[ ! -s $dd_empty_log ]] || fail "main dd without args triggered restart: $(<"$dd_empty_log")"

del_fail_case=$(setup_entry_fixture del-fail 0)
del_fail_log="$del_fail_case/service.log"
: >"$del_fail_log"
printf '%s\n' '{"inbounds":[{"tag":"Shadowsocks-21001.json","type":"shadowsocks","listen":"::","listen_port":21001,"method":"aes-128-gcm","password":"secret"}]}' \
    >"$del_fail_case/root/etc/sing-box/conf/Shadowsocks-21001.json"
del_fail_out=$(
    FAIL_UNIT=sing-box SERVICE_LOG="$del_fail_log" PATH="$del_fail_case/bin:$PATH" bash -c '
        source "$1"
        is_dont_auto_exit=1
        main del Shadowsocks-21001.json
    ' _ "$del_fail_case/root/etc/sing-box/sh/src/core.sh" 2>&1
)
del_fail_rc=$?
[[ $del_fail_rc != 0 ]] || fail "main del on lifecycle failure with is_dont_auto_exit=1 unexpectedly returned 0: $del_fail_out"
[[ $del_fail_out != *'已删除:'* ]] || fail "main del printed '已删除:' despite lifecycle failure: $del_fail_out"
[[ -f $del_fail_case/root/etc/sing-box/conf/Shadowsocks-21001.json ]] || fail "failed main del did not preserve node config"

add_lock_case=$(setup_entry_fixture "add-lock-sing-box" 1)
add_lock_log="$add_lock_case/service.log"
: >"$add_lock_log"
add_lock_out=$(
    WITH_CADDY=1 FAIL_UNIT=sing-box SERVICE_LOG="$add_lock_log" PATH="$add_lock_case/bin:$PATH" bash -c '
        source "$1"
        init_core_ver
        init_caddy_probe full
        main add wss locktest.example.com 11111111-1111-1111-1111-111111111111 /ws
    ' _ "$add_lock_case/root/etc/sing-box/sh/src/core.sh" 2>&1
)
add_lock_rc=$?
[[ $add_lock_rc != 0 ]] || fail "add wss should fail when sing-box restart fails: $add_lock_out"
[[ $add_lock_out == *'服务重启失败'* ]] || fail "add wss missing restart failure feedback: $add_lock_out"
lock_file="$add_lock_case/root/etc/sing-box/.frontend-state/lock"
if [[ -e $lock_file ]] && ! flock -n "$lock_file" true; then
    fail "add() leaked shared_config_lock when sing-box failed"
fi

# Domain add with Caddy present must leave Caddy files and service untouched.
add_ext_case=$(setup_entry_fixture "add-external-frontend" 1)
add_ext_log="$add_ext_case/service.log"
: >"$add_ext_log"
caddyfile_before=$(cat "$add_ext_case/root/etc/caddy/Caddyfile")
add_ext_out=$(
    WITH_CADDY=1 FAIL_UNIT=caddy SERVICE_LOG="$add_ext_log" PATH="$add_ext_case/bin:$PATH" bash -c '
        source "$1"
        init_core_ver
        init_caddy_probe full
        main add wss locktest.example.com 11111111-1111-1111-1111-111111111111 /ws
        rc=$?
        lock_file="$is_core_dir/.frontend-state/lock"
        if [[ -e $lock_file ]] && ! flock -n "$lock_file" true; then
            echo "LOCK_LEAKED"
            exit 98
        fi
        exit "$rc"
    ' _ "$add_ext_case/root/etc/sing-box/sh/src/core.sh" 2>&1
)
add_ext_rc=$?
[[ $add_ext_rc == 0 && $add_ext_out != *LOCK_LEAKED* ]] || fail "external-frontend add failed or leaked shared_config_lock: $add_ext_out"
[[ -z $(find "$add_ext_case/root/etc/caddy" -name '*.conf' -print -quit) ]] || fail "external-frontend add wrote Caddy site files"
[[ $(cat "$add_ext_case/root/etc/caddy/Caddyfile") == "$caddyfile_before" ]] || fail "external-frontend add modified the Caddyfile"
! grep -Fq 'restart caddy' "$add_ext_log" || fail "external-frontend add restarted Caddy: $(<"$add_ext_log")"
ext_node=$(find "$add_ext_case/root/etc/sing-box/conf" -maxdepth 1 -name 'VMess-WS-TLS-*.json' -print -quit)
[[ $ext_node && $(jq -r '.inbounds[0].listen' "$ext_node") == '127.0.0.1' ]] || fail "external-frontend add did not create a loopback node: $add_ext_out"

echo 'PASS: tests-restart-failure.sh'
