#!/usr/bin/env bash
set -o pipefail
repo_root=$(cd "$(dirname "$0")" && pwd)
CORE_FILE="$repo_root/src/core.sh" REPO_ROOT=$repo_root bash <<'CASE' || exit 1
set -o pipefail
. "$REPO_ROOT/tests-common.sh"
fail() { printf 'FAIL(%s): %s\n' "$CORE_FILE" "$*"; exit 1; }
workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT
source "$CORE_FILE"
is_core_dir=$workdir/core
is_conf_dir=$workdir/conf
is_config_json=$workdir/config.json
is_core_bin=$workdir/sing-box
is_dont_auto_exit=
export ip=203.0.113.10 is_dont_get_ip=1
mkdir -p "$is_conf_dir" "$is_core_dir"
printf '%s\n' '#!/bin/bash' '[[ $1 == generate ]] && printf "Private key: private-key-value\\nPublic key: public-key-value\\n"' '[[ $1 == check && -f ${REJECT_CHECK_FILE:-/nonexistent} ]] && exit 1' 'exit 0' >"$is_core_bin"
chmod +x "$is_core_bin"
export REJECT_CHECK_FILE=$workdir/reject-check
: >"$workdir/manage.log"
: >"$workdir/sys.log"
manage() { printf '%s\n' "$*" >>"$workdir/manage.log"; }
systemctl() {
    printf '%s\n' "$*" >>"$workdir/sys.log"
    case $1 in
    restart)
        if [[ -f $workdir/fail-restart ]]; then rm "$workdir/fail-restart"; return 1; fi
        [[ ! -f $is_conf_dir/VLESS-REALITY-12345.json ]] || jq -r '.inbounds[0].listen' "$is_conf_dir/VLESS-REALITY-12345.json" >"$workdir/active-listen"
        ;;
    is-active) : ;;
    show) echo 1234 ;;
    esac
}
sleep() { :; }
node_port_used() { :; }
cat >"$is_conf_dir/VLESS-REALITY-12345.json" <<'JSON'
{"inbounds":[{"tag":"VLESS-REALITY-12345.json","type":"vless","listen":"::","listen_port":12345,"users":[{"uuid":"11111111-1111-1111-1111-111111111111"}],"tls":{"enabled":true,"server_name":"old.example.com","reality":{"enabled":true,"private_key":"abcdefghijklmnopqrstuvwxyz1234567890abcd"}}}],"outbounds":[{"type":"direct"},{"tag":"public_key_abcdabcdabcdabcdabcdabcdabcdabcdabcdabcdabcd","type":"direct"}]}
JSON
# A competing operation must prevent a shared configuration change.
mkdir -p "$is_core_dir/.frontend-state"
(flock -x 9; touch "$workdir/locked"; while [[ ! -e $workdir/release ]]; do /bin/sleep 0.02; done) 9>"$is_core_dir/.frontend-state/lock" &
lock_pid=$!
while [[ ! -e $workdir/locked ]]; do /bin/sleep 0.02; done
if (main change VLESS-REALITY-12345.json sni blocked.example.com >/dev/null 2>&1); then
    touch "$workdir/release"; wait "$lock_pid"; fail 'concurrent edit was not rejected'
fi
if (main change VLESS-REALITY-12345.json entry 127.0.0.1 >/dev/null 2>&1); then
    touch "$workdir/release"; wait "$lock_pid"; fail 'concurrent entry edit reported success'
fi
jq -e '.inbounds[0].listen == "::"' "$is_conf_dir/VLESS-REALITY-12345.json" >/dev/null || fail 'rejected edit changed listener'
touch "$workdir/release"
wait "$lock_pid"
if (main frontend status >/dev/null 2>&1); then fail 'removed frontend command accepted'; fi
# Old frontend state must have no effect on ordinary operations.
printf 'invalid old state\n' >"$is_core_dir/frontend.json"
(main add reality 23456 22222222-2222-2222-2222-222222222222 new.example.com >/dev/null) || fail 'create ordinary Reality node'
jq -e '.inbounds[0].listen == "::" and .inbounds[0].listen_port == 23456' "$is_conf_dir/VLESS-REALITY-23456.json" >/dev/null || fail 'new node default listener'
cp "$is_conf_dir/VLESS-REALITY-12345.json" "$workdir/original-node"
rm -f "$workdir/active-listen"
touch "$REJECT_CHECK_FILE"
if output=$(main change VLESS-REALITY-12345.json entry 127.0.0.1 2>&1); then fail 'invalid candidate reported success'; fi
[[ $output == *'完整候选节点配置校验失败'* ]] || fail "candidate validation failure not reported: $output"
cmp -s "$workdir/original-node" "$is_conf_dir/VLESS-REALITY-12345.json" || fail 'failed validation changed node'
[[ ! -e $workdir/active-listen ]] || fail 'failed validation restarted service'
rm "$REJECT_CHECK_FILE"
touch "$workdir/fail-restart"
if output=$(main change VLESS-REALITY-12345.json entry 127.0.0.1 2>&1); then fail 'failed service restart reported success'; fi
[[ $output == *'已恢复原配置并恢复服务'* ]] || fail "restart recovery not reported: $output"
cmp -s "$workdir/original-node" "$is_conf_dir/VLESS-REALITY-12345.json" || fail 'failed restart did not restore node'
[[ $(cat "$workdir/active-listen") == '::' ]] || fail 'failed restart did not restore running listener'
is_dont_show_info=1
info VLESS-REALITY-12345.json
[[ $is_url == *'@203.0.113.10:12345'* ]] || fail "failed restart changed share address: $is_url"
main change VLESS-REALITY-12345.json entry 127.0.0.1 >/dev/null || fail 'entry change'
jq -e '.inbounds[0].listen == "127.0.0.1"' "$is_conf_dir/VLESS-REALITY-12345.json" >/dev/null || fail 'entry changes listener'
[[ $(cat "$workdir/active-listen" 2>/dev/null) == 127.0.0.1 ]] || fail 'entry change applies the listener to the running service'
unset is_change_id
printf '4\n127.0.0.2\n' | main change VLESS-REALITY-12345.json >/dev/null 2>&1 || fail 'menu entry change'
[[ $(cat "$workdir/active-listen") == 127.0.0.2 ]] || fail 'menu entry change applies the listener to the running service'
main change VLESS-REALITY-12345.json entry 127.0.0.1 >/dev/null || fail 'restore entry after menu change'
main change VLESS-REALITY-12345.json port 12346 >/dev/null || fail 'port change'
node=$is_conf_dir/VLESS-REALITY-12346.json
jq -e '.inbounds[0].listen == "127.0.0.1" and .inbounds[0].listen_port == 12346' "$node" >/dev/null || fail 'port change preserves internal listener'
main change VLESS-REALITY-12346.json sni new.example.com >/dev/null || fail 'SNI change'
jq -e '.inbounds[0].listen == "127.0.0.1" and .inbounds[0].tls.server_name == "new.example.com"' "$node" >/dev/null || fail 'SNI change preserves internal listener'
is_dont_show_info=1
info VLESS-REALITY-12346.json
[[ $is_url == *'@127.0.0.1:12346'* ]] || fail "share URL uses selected entry and port: $is_url"
main del VLESS-REALITY-12346.json >/dev/null || fail 'delete'
[[ ! -e $node ]] || fail 'node was not deleted'
[[ $(cat "$is_core_dir/frontend.json") == 'invalid old state' ]] || fail 'old state was modified'
# Domain nodes are external-frontend targets: no Caddy install/config/DNS checks.
(
    is_sh_dir=$REPO_ROOT
    is_change= is_config_file= is_new_protocol= host= is_use_tls= is_use_host= is_use_uuid= is_use_path= is_use_port= port= uuid= path= password= is_dont_show_info=
    install_fake_caddy "$workdir/bin" "$workdir/caddy.log"
    export PATH="$workdir/bin:$PATH"
    : >"$workdir/caddy.log"
    : >"$workdir/manage.log"
    : >"$workdir/sys.log"
    get_port() { tmp_port=33333; }
    wget() { printf 'WGET:%s\n' "$*" >>"$workdir/wget.log"; return 1; }
    : >"$workdir/wget.log"
    assert_no_caddy() {
        local label=$1
        [[ ! -s $workdir/caddy.log ]] || fail "$label invoked Caddy: $(<"$workdir/caddy.log")"
        ! grep -Fiq caddy "$workdir/manage.log" || fail "$label issued a Caddy service action"
        ! grep -Fiq caddy "$workdir/sys.log" || fail "$label queried a Caddy service"
    }

    main add vws ext.example 33333333-3333-3333-3333-333333333333 /ws >/dev/null || fail 'external-frontend node creation'
    node=$is_conf_dir/VLESS-WS-TLS-33333.json
    jq -e '.inbounds[0].listen == "127.0.0.1" and .inbounds[0].listen_port == 33333 and .inbounds[0].transport.headers.host == "ext.example" and .inbounds[0].transport.path == "/ws" and .inbounds[0].users[0].uuid == "33333333-3333-3333-3333-333333333333"' "$node" >/dev/null || fail 'domain node listens on loopback with domain/uuid/path'
    assert_no_caddy 'domain add'
    [[ ! -s $workdir/wget.log ]] || fail "domain add ran a DNS probe: $(<"$workdir/wget.log")"
    jq -e 'has("caddy_https_port") | not' "$is_conf_dir/.quan-meta/VLESS-WS-TLS-33333.json.meta.json" >/dev/null || fail 'domain add wrote Caddy metadata'

    info_output=$(main info VLESS-WS-TLS-33333.json 2>&1) || fail 'domain node info'
    [[ $info_output == *'外部前置：请自行维护 Caddy 与域名解析'* ]] || fail "domain info missing external-frontend notice: $info_output"
    [[ $is_url == 'vless://33333333-3333-3333-3333-333333333333@ext.example:443?'* ]] || fail "domain share link must use fixed port 443: $is_url"

    # Invalid and conflicting internal ports are rejected before any state changes.
    cp "$node" "$workdir/domain-before-port-change"
    if output=$(main change VLESS-WS-TLS-33333.json port 99999 2>&1); then fail 'domain port change accepted an invalid port'; fi
    cmp -s "$workdir/domain-before-port-change" "$node" || fail 'invalid domain port change modified the node'
    printf '{"inbounds":[{"tag":"VLESS-WS-TLS-34444.json","type":"vless","listen":"127.0.0.1","listen_port":34444,"users":[{"uuid":"55555555-5555-5555-5555-555555555555"}],"tls":{"enabled":true},"transport":{"type":"ws","path":"/x","headers":{"host":"x.example"}}}]}\n' >"$is_conf_dir/VLESS-WS-TLS-34444.json"
    if output=$(main change VLESS-WS-TLS-33333.json port 34444 2>&1); then fail 'domain port change accepted an occupied port'; fi
    cmp -s "$workdir/domain-before-port-change" "$node" || fail 'conflicting domain port change modified the node'
    rm "$is_conf_dir/VLESS-WS-TLS-34444.json"

    main change VLESS-WS-TLS-33333.json port 34443 >/dev/null || fail 'domain port change'
    [[ ! -e $node ]] || fail 'domain port change left the old node behind'
    node=$is_conf_dir/VLESS-WS-TLS-34443.json
    jq -e '.inbounds[0].listen == "127.0.0.1" and .inbounds[0].listen_port == 34443 and .inbounds[0].transport.headers.host == "ext.example" and .inbounds[0].transport.path == "/ws" and .inbounds[0].users[0].uuid == "33333333-3333-3333-3333-333333333333"' "$node" >/dev/null || fail 'domain port change must update internal listener and preserve domain/uuid/path'
    is_dont_show_info=1 info VLESS-WS-TLS-34443.json
    [[ $is_url == 'vless://33333333-3333-3333-3333-333333333333@ext.example:443?'* ]] || fail "domain share link after port change must stay on 443: $is_url"
    is_dont_show_info=

    main change VLESS-WS-TLS-34443.json host new.example >/dev/null || fail 'domain host change'
    jq -e '.inbounds[0].listen == "127.0.0.1" and .inbounds[0].listen_port == 34443 and .inbounds[0].transport.headers.host == "new.example" and .inbounds[0].transport.path == "/ws"' "$node" >/dev/null || fail 'domain host change must preserve internal listener and path'
    is_dont_show_info=1 info VLESS-WS-TLS-34443.json
    [[ $is_url == 'vless://33333333-3333-3333-3333-333333333333@new.example:443?'* ]] || fail "domain share link after host change must use new domain and 443: $is_url"
    is_dont_show_info=

    main change VLESS-WS-TLS-34443.json path /ws2 >/dev/null || fail 'domain path change'
    jq -e '.inbounds[0].transport.path == "/ws2" and .inbounds[0].transport.headers.host == "new.example"' "$node" >/dev/null || fail 'domain path change must preserve host'
    assert_no_caddy 'domain change'
    [[ ! -s $workdir/wget.log ]] || fail "domain change ran a DNS probe: $(<"$workdir/wget.log")"

    if (main change VLESS-WS-TLS-34443.json web example.com >/dev/null 2>&1); then fail 'removed change web accepted'; fi
    if (main change VLESS-WS-TLS-34443.json proxy-site example.com >/dev/null 2>&1); then fail 'removed change proxy-site accepted'; fi
    if (main no-auto-tls >/dev/null 2>&1); then fail 'removed no-auto-tls accepted'; fi
    if (main host-test >/dev/null 2>&1); then fail 'removed host-test accepted'; fi
    if (main install-caddy >/dev/null 2>&1); then fail 'removed install-caddy accepted'; fi
    if (main fix-caddyfile >/dev/null 2>&1); then fail 'removed fix-caddyfile accepted'; fi
    if (main update caddy >/dev/null 2>&1); then fail 'removed update caddy accepted'; fi
    if (main start caddy >/dev/null 2>&1); then fail 'removed start caddy accepted'; fi
    if (main stop caddy >/dev/null 2>&1); then fail 'removed stop caddy accepted'; fi
    if (main restart caddy >/dev/null 2>&1); then fail 'removed restart caddy accepted'; fi

    main fix VLESS-WS-TLS-34443.json >/dev/null || fail 'domain fix'
    main fix-all >/dev/null || fail 'domain fix-all'
    jq -e '.inbounds[0].listen == "127.0.0.1" and .inbounds[0].listen_port == 34443 and .inbounds[0].transport.headers.host == "new.example" and .inbounds[0].transport.path == "/ws2"' "$node" >/dev/null || fail 'domain fix-all changed node parameters'
    assert_no_caddy 'domain fix'

    main del VLESS-WS-TLS-34443.json >/dev/null || fail 'domain delete'
    [[ ! -e $node ]] || fail 'domain node was not deleted'
    assert_no_caddy 'domain delete'

    # Existing domain nodes with legacy Caddy metadata stay read-only on view.
    cat >"$is_conf_dir/VLESS-WS-TLS-36000.json" <<'JSON'
{"inbounds":[{"tag":"VLESS-WS-TLS-36000.json","type":"vless","listen":"127.0.0.1","listen_port":36000,"users":[{"uuid":"44444444-4444-4444-4444-444444444444"}],"tls":{"enabled":true,"key_path":"/etc/sing-box/bin/tls.key","certificate_path":"/etc/sing-box/bin/tls.cer"},"transport":{"type":"ws","path":"/legacy","headers":{"host":"legacy.example"}}}],"outbounds":[{"type":"direct"}]}
JSON
    printf '{"outbound_mode":"V4优先","caddy_https_port":"8443"}\n' >"$is_conf_dir/.quan-meta/VLESS-WS-TLS-36000.json.meta.json"
    node_snapshot=$(cat "$is_conf_dir/VLESS-WS-TLS-36000.json" "$is_conf_dir/.quan-meta/VLESS-WS-TLS-36000.json.meta.json")
    legacy_out=$(main info VLESS-WS-TLS-36000.json 2>&1) || fail 'legacy domain info'
    [[ $legacy_out == *'外部前置：请自行维护 Caddy 与域名解析'* ]] || fail "legacy domain info missing notice: $legacy_out"
    is_dont_show_info=1 info VLESS-WS-TLS-36000.json
    [[ $is_url == 'vless://44444444-4444-4444-4444-444444444444@legacy.example:443?'* ]] || fail "legacy domain share link must ignore Caddy metadata port: $is_url"
    is_dont_show_info=
    assert_no_caddy 'legacy domain info'
    [[ $(cat "$is_conf_dir/VLESS-WS-TLS-36000.json" "$is_conf_dir/.quan-meta/VLESS-WS-TLS-36000.json.meta.json") == "$node_snapshot" ]] || fail 'legacy domain info modified node or metadata'
    main del VLESS-WS-TLS-36000.json >/dev/null || fail 'legacy domain delete'
    [[ ! -e $is_conf_dir/VLESS-WS-TLS-36000.json ]] || fail 'legacy domain node was not deleted'
    assert_no_caddy 'legacy domain delete'

    # AnyTLS only keeps the self-signed/IP path; the removed domain argument is rejected.
    is_change= is_config_file= is_config_name= is_new_protocol= is_protocol= host= path= port= uuid= password=
    is_use_tls= is_use_host= is_use_port= is_use_pass= is_dont_show_info= is_dont_auto_exit=
    : >"$workdir/wget.log"
    if (main add anytls 35555 pass123 example.com >/dev/null 2>&1); then fail 'AnyTLS domain argument accepted'; fi
    [[ ! -e $is_conf_dir/AnyTLS-35555.json ]] || fail 'rejected AnyTLS domain add wrote a node'
    main add anytls 35555 pass123 >/dev/null || fail 'AnyTLS self-signed creation'
    anytls_node=$is_conf_dir/AnyTLS-35555.json
    [[ -f $anytls_node ]] || fail 'AnyTLS node missing'
    jq -e '.inbounds[0].type == "anytls" and .inbounds[0].tls.enabled == true and (.inbounds[0].tls | has("certificate_provider") | not) and (.inbounds[0].tls | has("acme") | not)' "$anytls_node" >/dev/null || fail 'AnyTLS must use self-signed TLS without ACME'
    is_dont_show_info=1 info AnyTLS-35555.json
    [[ $is_url == 'anytls://pass123@203.0.113.10:35555?insecure=1&allowInsecure=1'* ]] || fail "AnyTLS share link must use IP direct path: $is_url"
    is_dont_show_info=
    assert_no_caddy 'AnyTLS add'
    [[ ! -s $workdir/wget.log ]] || fail "AnyTLS add ran a DNS probe: $(<"$workdir/wget.log")"
) || fail 'external-frontend domain lifecycle'
flock -n "$is_core_dir/.frontend-state/lock" -c true || fail 'external-frontend lifecycle did not release shared lock'
CASE
echo 'PASS: ordinary Reality lifecycle remains independent of external frontend'
