#!/usr/bin/env bash
# Node workflow seam tests. The workflow module is loaded directly so these
# tests do not need the core dispatcher or its unrelated menu branches.
set -uo pipefail

repo_root=$(cd "$(dirname "$0")" && pwd)
fail() {
    echo "FAIL: $*" >&2
    exit 1
}

[[ -f "$repo_root/src/node-workflow.sh" ]] || fail 'missing node workflow module'
grep -Fq 'node-workflow' "$repo_root/src/core.sh" || fail 'core.sh does not load node-workflow'

CORE_FILE="$repo_root/src/node-workflow.sh" bash <<'CASE' || exit 1
set -o pipefail
source "$CORE_FILE"

msg() { printf '%s\n' "$*"; }
err() { printf 'ERR:%s\n' "$*"; return 1; }
protocol_list=(VLESS-REALITY Shadowsocks)
is_no_auto_tls=
menu_select() {
    printf -v "$2" '%s' Shadowsocks
    return 0
}

select_node_protocol || exit 10
[[ $is_new_protocol == Shadowsocks ]] || {
    printf 'FAIL: direct workflow module did not expose protocol selection\n' >&2
    exit 11
}

select_node_protocol() {
    return 2
}
is_change=
output=$(add '' 2>&1)
status=$?
[[ $status == 2 ]] || {
    printf 'FAIL: canceled add returned %s: %s\n' "$status" "$output" >&2
    exit 12
}
[[ $output == *'已取消添加节点，返回节点管理菜单。'* ]] || {
    printf 'FAIL: canceled add message missing: %s\n' "$output" >&2
    exit 13
}
CASE

echo 'PASS: node workflow direct seam'

REPO_ROOT="$repo_root" bash <<'CASE' || { status=$?; echo "FAIL: node lifecycle seam (rc=$status)" >&2; exit "$status"; }
set -uo pipefail
source "$REPO_ROOT/src/meta.sh"
source "$REPO_ROOT/src/uri.sh"
source "$REPO_ROOT/src/route.sh"

case_dir=$(mktemp -d)
trap 'rm -rf "$case_dir"' EXIT
is_conf_dir="$case_dir/conf"
is_config_json="$case_dir/config.json"
is_core_dir="$case_dir/core"
is_core_bin="$case_dir/fake-core"
mkdir -p "$is_conf_dir/.quan-meta" "$is_core_dir"
printf '{"outbounds":[]}' >"$is_config_json"
cat >"$is_core_bin" <<'FAKE_CORE'
#!/usr/bin/env bash
if [[ $1 == check ]]; then
    [[ ${reject_check:-0} == 1 ]] && exit 1
    jq -e 'type == "object"' "$3" >/dev/null
fi
FAKE_CORE
chmod +x "$is_core_bin"

shared_config_lock() { return 0; }
shared_config_unlock() { :; }
is_test() { return 1; }
restart_calls=0
restart_fail_once=
manage_restart_confirmed() {
    restart_calls=$((restart_calls + 1))
    if [[ $restart_fail_once ]]; then
        restart_fail_once=
        return 1
    fi
    return 0
}
render_runtime_node_outbound_modes() {
    cp "$1" "$2"
}

printf '{"inbounds":[{"tag":"legacy.json","type":"shadowsocks","listen_port":12344}]}\n' >"$is_conf_dir/legacy.json"
printf '{"node_name":"旧节点"}\n' >"$is_conf_dir/.quan-meta/legacy.json.meta.json"
node_json='{"inbounds":[{"tag":"node.json","type":"shadowsocks","listen_port":12345}]}'
apply_node_config_lifecycle add node.json node.json "$node_json" '{"outbound_mode":"V4优先","node_name":"新节点"}' || exit 20
[[ -f "$is_conf_dir/node.json" ]] || exit 21
jq -e '.node_name == "新节点"' "$is_conf_dir/.quan-meta/node.json.meta.json" >/dev/null || exit 22
jq -e '.outbound_mode == "V4优先" and .node_name == "旧节点"' "$is_conf_dir/.quan-meta/legacy.json.meta.json" >/dev/null || exit 221

updated_json='{"inbounds":[{"tag":"node.json","type":"shadowsocks","listen_port":23456}]}'
apply_node_config_lifecycle replace node.json node.json "$updated_json" '{"outbound_mode":"V4优先","node_name":"修改后"}' || exit 23
jq -e '.inbounds[0].listen_port == 23456' "$is_conf_dir/node.json" >/dev/null || exit 24
jq -e '.node_name == "修改后"' "$is_conf_dir/.quan-meta/node.json.meta.json" >/dev/null || exit 25

apply_node_outbound_mode node.json 仅V4 || exit 26
jq -e '.outbound_mode == "仅V4"' "$is_conf_dir/.quan-meta/node.json.meta.json" >/dev/null || exit 27

sync_entry_addr_config_unlocked node.json 203.0.113.20 >/dev/null || exit 28
jq -e '.entry_addr == "203.0.113.20"' "$is_conf_dir/.quan-meta/node.json.meta.json" >/dev/null || exit 29
cp "$is_conf_dir/node.json" "$case_dir/entry.before.node"
cp "$is_conf_dir/.quan-meta/node.json.meta.json" "$case_dir/entry.before.meta"
cp "$is_config_json" "$case_dir/entry.before.config"
restart_fail_once=1
if sync_entry_addr_config_unlocked node.json 203.0.113.21 >/dev/null; then
    exit 291
fi
cmp -s "$case_dir/entry.before.node" "$is_conf_dir/node.json" || exit 292
cmp -s "$case_dir/entry.before.meta" "$is_conf_dir/.quan-meta/node.json.meta.json" || exit 293
cmp -s "$case_dir/entry.before.config" "$is_config_json" || exit 294

apply_node_config_lifecycle delete node.json || exit 30
[[ ! -e "$is_conf_dir/node.json" && ! -e "$is_conf_dir/.quan-meta/node.json.meta.json" ]] || exit 31

apply_node_config_lifecycle add recovery.json recovery.json "$node_json" '{"outbound_mode":"V4优先"}' || exit 32
cp "$is_config_json" "$case_dir/config.before"
restart_fail_once=1
if apply_node_config_lifecycle add failed.json failed.json "$node_json" '{"outbound_mode":"V4优先"}'; then
    exit 33
fi
[[ ! -e "$is_conf_dir/failed.json" && ! -e "$is_conf_dir/.quan-meta/failed.json.meta.json" ]] || exit 34
cmp -s "$case_dir/config.before" "$is_config_json" || exit 35

export reject_check=1
if apply_node_config_lifecycle add invalid.json invalid.json "$node_json" '{"outbound_mode":"V4优先"}'; then
    exit 36
fi
[[ ! -e "$is_conf_dir/invalid.json" && ! -e "$is_conf_dir/.quan-meta/invalid.json.meta.json" ]] || exit 37
echo 'PASS: node lifecycle high-level seam'
CASE
