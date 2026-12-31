#!/usr/bin/env bash
set -o pipefail
repo_root=$(cd "$(dirname "$0")" && pwd)
. "$(dirname "$0")/tests-common.sh"
export -f init_core_case

CORE_FILE="$repo_root/src/core.sh" bash <<'CASE' || exit 1
source "$CORE_FILE"
init_core_case
is_main_start=1
fail() { echo "FAIL($CORE_FILE): $*"; exit 1; }

# 1. Node menu summary lists current nodes above unchanged action numbers.
for n in 1 2; do
    printf '{"inbounds":[{"type":"shadowsocks","listen_port":%s,"method":"aes-128-gcm","password":"p"}]}\n' "$((30000 + n))" >"$is_conf_dir/node$n.json"
done
output=$(printf '0\n' | node_menu 2>&1)
grep -Fq '当前节点（2）' <<<"$output" || fail "node summary shows count: $output"
grep -Fq '1. node1 · Shadowsocks · :30001 · IPv4 优先' <<<"$output" || fail "node summary shows first node label: $output"
grep -Fq '2. node2 · Shadowsocks · :30002 · IPv4 优先' <<<"$output" || fail "node summary shows second node label: $output"
for item in '1) 添加节点' '2) 修改节点' '3) 查看节点' '4) ' '删除节点' '0) 返回上级'; do
    grep -Fq "$item" <<<"$output" || fail "node menu keeps action '$item': $output"
done

# 2. More than five nodes lists five entries and points to the full list.
for n in 3 4 5 6 7; do
    printf '{"inbounds":[{"type":"shadowsocks","listen_port":%s,"method":"aes-128-gcm","password":"p"}]}\n' "$((30000 + n))" >"$is_conf_dir/node$n.json"
done
output=$(printf '0\n' | node_menu 2>&1)
grep -Fq '当前节点（7）' <<<"$output" || fail "node summary shows total count: $output"
grep -Fq '5. node5' <<<"$output" || fail "node summary lists the fifth node: $output"
grep -Fq '共 7 个，其余在「查看节点」中列出' <<<"$output" || fail "node summary explains truncation: $output"
[[ $output != *'6. node6'* ]] || fail "node summary caps visible entries at five: $output"

# 3. Unreadable node config falls back to its filename without blocking the menu.
rm -f "$is_conf_dir"/node*.json
printf '{broken' >"$is_conf_dir/bad.json"
output=$(printf '0\n' | node_menu 2>&1)
grep -Fq '当前节点（1）' <<<"$output" || fail "node summary still counts unreadable node: $output"
grep -Fq '1. bad.json' <<<"$output" || fail "node summary falls back to filename: $output"
grep -Fq '1) 添加节点' <<<"$output" || fail "unreadable node does not block node menu: $output"
CASE

CORE_FILE="$repo_root/src/core.sh" bash <<'CASE' || exit 1
source "$CORE_FILE"
init_core_case
is_main_start=1
fail() { echo "FAIL($CORE_FILE): $*"; exit 1; }

# 1. Relay menu summary lists current rules above unchanged action numbers.
for p in 10000 10001; do
    printf '{"inbounds":[{"tag":"relay-%s.json","type":"direct","listen":"::","listen_port":%s,"override_address":"203.0.113.10","override_port":%s}]}\n' "$p" "$p" "$((p + 10000))" >"$is_conf_dir/relay-$p.json"
done
output=$(printf '0\n' | relay_menu 2>&1)
grep -Fq '当前端口转发（2）' <<<"$output" || fail "relay summary shows count: $output"
grep -Fq '1. 监听 :10000 → 203.0.113.10:20000（TCP/UDP）' <<<"$output" || fail "relay summary shows first rule: $output"
grep -Fq '2. 监听 :10001 → 203.0.113.10:20001（TCP/UDP）' <<<"$output" || fail "relay summary shows second rule: $output"
for item in '1) 添加端口转发' '2) 查看端口转发' '3) 编辑备注' '4) ' '删除端口转发' '0) 返回上级'; do
    grep -Fq "$item" <<<"$output" || fail "relay menu keeps action '$item': $output"
done

# 2. More than five relays lists five entries and points to the full list.
for p in 10002 10003 10004 10005 10006; do
    printf '{"inbounds":[{"tag":"relay-%s.json","type":"direct","listen":"::","listen_port":%s,"override_address":"203.0.113.10","override_port":%s}]}\n' "$p" "$p" "$((p + 10000))" >"$is_conf_dir/relay-$p.json"
done
output=$(printf '0\n' | relay_menu 2>&1)
grep -Fq '当前端口转发（7）' <<<"$output" || fail "relay summary shows total count: $output"
grep -Fq '5. 监听 :10004' <<<"$output" || fail "relay summary lists the fifth rule: $output"
grep -Fq '共 7 个，其余在「查看端口转发」中列出' <<<"$output" || fail "relay summary explains truncation: $output"
[[ $output != *'6. 监听 :10005'* ]] || fail "relay summary caps visible entries at five: $output"

# 3. Unreadable relay config degrades to filename-derived port without blocking the menu.
rm -f "$is_conf_dir"/relay-*.json
printf '{broken' >"$is_conf_dir/relay-12000.json"
output=$(printf '0\n' | relay_menu 2>&1)
grep -Fq '当前端口转发（1）' <<<"$output" || fail "relay summary still counts unreadable relay: $output"
grep -Fq '1. 监听 :12000 → :（TCP/UDP）' <<<"$output" || fail "relay summary degrades to filename-derived port: $output"
grep -Fq '1) 添加端口转发' <<<"$output" || fail "unreadable relay does not block relay menu: $output"
CASE

echo "PASS: panel menu summaries"
