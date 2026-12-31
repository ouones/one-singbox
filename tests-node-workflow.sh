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
