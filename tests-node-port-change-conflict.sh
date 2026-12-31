#!/usr/bin/env bash
set -o pipefail

repo_root=$(cd "$(dirname "$0")" && pwd)

workdir=$(mktemp -d)
cleanup() {
    rm -rf "$workdir"
}
trap cleanup EXIT

fake_core="$workdir/fake-sing-box"
cat >"$fake_core" <<'FAKE_CORE'
#!/usr/bin/env bash
case ${1:-} in
version)
    printf 'sing-box version 1.14.10\n'
    ;;
check)
    exit 0
    ;;
esac
FAKE_CORE
chmod +x "$fake_core"

fail() {
    echo "FAIL: $1"
    exit 1
}

run_core_case() {
    local core_file=$1
    CORE_FILE="$core_file" FAKE_CORE="$fake_core" bash <<'CASE' || exit 1
set -o pipefail

fail() {
    echo "FAIL: $1"
    exit 1
}

case_dir=$(mktemp -d)
trap 'rm -rf "$case_dir"' EXIT
source "$CORE_FILE"
is_core_dir="$case_dir/core"
is_conf_dir="$case_dir/conf"
is_config_json="$case_dir/config.json"
is_core_bin="$FAKE_CORE"
is_core_ver=1.14.10
is_systemd=1
is_core=sing-box
ip=203.0.113.10
is_dont_get_ip=1
mkdir -p "$is_conf_dir"
printf '{"outbounds":[{"tag":"direct","type":"direct"}]}\n' >"$is_config_json"
manage_log="$case_dir/manage.log"
: >"$manage_log"
manage() { printf '%s\n' "$*" >>"$manage_log"; }
systemctl() {
    case ${1:-} in
    restart) manage restart "${2:-$is_core}" ;;
    is-active) return 0 ;;
    show) printf '12345\n' ;;
    *) return 1 ;;
    esac
}
node_port_used() { :; }
is_port_used() { return 1; }
sleep() { command sleep 0.001; }

# 1. Changing a node to a port already saved by another node must fail.
(main add ss 10001 pass123 aes-128-gcm) >/dev/null 2>&1 || fail "ss node add should succeed"
(main add snell 10002 supplied-psk-123 5) >/dev/null 2>&1 || fail "snell node add should succeed"
ss_before=$(cat "$is_conf_dir/Shadowsocks-10001.json")
snell_before=$(cat "$is_conf_dir/snell-10002.json")
change_out=$(main change Shadowsocks-10001.json port 10002 2>&1) && fail "changing to another node's saved port must fail: $change_out"
[[ $change_out == *"已被现有配置占用"* ]] || fail "port conflict should explain the saved-config conflict: $change_out"
[[ ! -f $is_conf_dir/Shadowsocks-10002.json ]] || fail "conflicting change must not create Shadowsocks-10002.json"
[[ $(cat "$is_conf_dir/Shadowsocks-10001.json") == "$ss_before" ]] || fail "conflicting change must leave the original node unchanged"
[[ $(cat "$is_conf_dir/snell-10002.json") == "$snell_before" ]] || fail "conflicting change must leave the other node unchanged"

# 2. Changing a node to a relay's saved port must fail.
(main relay add 10003 203.0.113.10 20000) >/dev/null 2>&1 || fail "relay add should succeed"
(main add ss 10004 pass123 aes-128-gcm) >/dev/null 2>&1 || fail "second ss node add should succeed"
change_relay_out=$(main change Shadowsocks-10004.json port 10003 2>&1) && fail "changing to a relay's saved port must fail: $change_relay_out"
[[ $change_relay_out == *"已被现有配置占用"* ]] || fail "relay port conflict should explain the saved-config conflict: $change_relay_out"
[[ ! -f $is_conf_dir/Shadowsocks-10003.json ]] || fail "conflicting relay-port change must not create Shadowsocks-10003.json"
[[ -f $is_conf_dir/Shadowsocks-10004.json ]] || fail "conflicting relay-port change must keep the original node"

# 3. A non-conflicting port change must still succeed.
(main change Shadowsocks-10001.json port 10005) >/dev/null 2>&1 || fail "free port change should succeed"
[[ -f $is_conf_dir/Shadowsocks-10005.json && ! -f $is_conf_dir/Shadowsocks-10001.json ]] || fail "free port change should rename the node config"
grep -q "restart" "$manage_log" || fail "successful port change should restart the service"
CASE
}

run_core_case "$repo_root/src/core.sh"
echo "PASS: node port changes reject saved-config conflicts"
