#!/usr/bin/env bash
set -o pipefail

. "$(dirname "$0")/tests-common.sh"
init_test_env

CORE_FILE="$repo_root/src/core.sh" REPO_ROOT="$repo_root" CASE_DIR="$workdir/h2" bash <<'CASE' || exit 1
set -o pipefail
fail() { echo "FAIL(h2): $*" >&2; exit 1; }
source "$CORE_FILE"
is_core_dir=$CASE_DIR/core
is_conf_dir=$CASE_DIR/conf
is_config_json=$CASE_DIR/config.json
is_core_bin=$CASE_DIR/sing-box
is_dont_auto_exit=
is_dont_test_host=1
is_dont_get_ip=1
ip=203.0.113.10
export ip
mkdir -p "$is_conf_dir" "$is_core_dir"
cat >"$is_core_bin" <<'FAKE'
#!/usr/bin/env bash
[[ $1 == check ]] && exit 0
exit 0
FAKE
chmod +x "$is_core_bin"
manage() { :; }
systemctl() { case $1 in is-active) : ;; show) echo 1234 ;; esac; }
sleep() { :; }
node_port_used() { :; }
is_sh_dir=$REPO_ROOT
is_caddy=1
is_caddy_dir=$CASE_DIR/caddy
is_caddyfile=$is_caddy_dir/Caddyfile
is_caddy_conf=$is_caddy_dir/conf.d
is_https_port=443
is_http_port=80
mkdir -p "$is_caddy_dir"

main add h2 h2.example 44444444-4444-4444-4444-444444444444 /h2p >/dev/null 2>&1 || fail 'h2 node add failed'
site=$is_caddy_conf/h2.example.conf
[[ -s $site ]] || fail 'missing h2 site config'
grep -Fq 'reverse_proxy /h2p https://127.0.0.1:' "$site" || fail "h2 upstream must use TLS: $(cat "$site")"
grep -Fq 'h2c://' "$site" && fail "h2 upstream must not use h2c: $(cat "$site")"
grep -Fq 'tls_insecure_skip_verify' "$site" || fail 'h2 upstream must skip self-signed verification'
node=$(ls "$is_conf_dir"/*HTTP2*.json)
jq -e '.inbounds[0].tls.enabled == true' "$node" >/dev/null || fail 'h2 node should keep TLS enabled'
CASE

CORE_FILE="$repo_root/src/core.sh" REPO_ROOT="$repo_root" CASE_DIR="$workdir/state" bash <<'CASE' || exit 1
set -o pipefail
fail() { echo "FAIL(state): $*" >&2; exit 1; }
source "$CORE_FILE"
is_core_dir=$CASE_DIR/core
is_conf_dir=$CASE_DIR/conf
is_config_json=$CASE_DIR/config.json
is_core_bin=$CASE_DIR/sing-box
is_dont_auto_exit=
is_dont_test_host=1
is_dont_get_ip=1
ip=203.0.113.10
export ip
mkdir -p "$is_conf_dir" "$is_core_dir"
cat >"$is_core_bin" <<'FAKE'
#!/usr/bin/env bash
[[ $1 == check ]] && exit 0
exit 0
FAKE
chmod +x "$is_core_bin"
manage() { printf '%s\n' "$*" >>"$CASE_DIR/manage.log"; }
systemctl() { case $1 in is-active) : ;; show) echo 1234 ;; esac; }
sleep() { :; }
node_port_used() { :; }
is_sh_dir=$REPO_ROOT
is_caddy=1
is_install_caddy=1
is_caddy_dir=$CASE_DIR/caddy
is_caddyfile=$is_caddy_dir/Caddyfile
is_caddy_conf=$is_caddy_dir/conf.d
is_https_port=443
is_http_port=80
mkdir -p "$is_caddy_dir"

main add wss a.example 11111111-1111-1111-1111-111111111111 /ws-a >/dev/null 2>&1 || fail 'add a failed'
[[ -s $is_caddyfile ]] || fail 'Caddyfile was not created'
printf '# keep-marker\n' >>"$is_caddyfile"
first_node=$(ls "$is_conf_dir"/VMess-WS-TLS-*.json)
unset port

main add wss b.example 22222222-2222-2222-2222-222222222222 /ws-b >/dev/null 2>&1 || fail 'add b failed'
grep -Fq '# keep-marker' "$is_caddyfile" || fail 'subsequent add rewrote the Caddyfile'
grep -Fq 'a.example:443' "$is_caddy_conf/a.example.conf" || fail 'site a should listen on 443'
grep -Fq 'b.example:443' "$is_caddy_conf/b.example.conf" || fail 'site b should listen on 443'

printf '%s\n' '{"inbounds":[{"tag":"relay-9443.json","type":"direct","listen":"::","listen_port":9443,"override_address":"203.0.113.1","override_port":20000}]}' >"$is_conf_dir/relay-9443.json"
if ( main change "$(basename "$first_node")" port 9443 >/dev/null 2>&1 ); then
    fail 'port change to a saved config port should fail'
fi
grep -Fq 'a.example:443' "$is_caddy_conf/a.example.conf" || fail 'failed port change modified site a'
rm -f "$is_conf_dir/relay-9443.json"

( main change "$(basename "$first_node")" port 8443 >/dev/null 2>&1 ) || fail 'change port failed'
grep -Fq 'a.example:8443' "$is_caddy_conf/a.example.conf" || fail 'change port did not update site a'
grep -Fq 'https_port 443' "$is_caddyfile" || fail 'change port modified the global Caddyfile port'

main info "$(basename "$first_node")" >"$CASE_DIR/info.out" 2>&1 || fail 'info a failed'
vmess_url=$(sed -n 's/.*\(vmess:\/\/[A-Za-z0-9=]*\).*/\1/p' "$CASE_DIR/info.out" | head -n1)
[[ $vmess_url ]] || fail 'info did not print a vmess share link'
[[ $(printf '%s' "${vmess_url#vmess://}" | base64 -d | jq -r .port) == 8443 ]] || fail 'info should use the node site port'
unset port

main add wss c.example 33333333-3333-3333-3333-333333333333 /ws-c >/dev/null 2>&1 || fail 'add c failed'
grep -Fq 'c.example:443' "$is_caddy_conf/c.example.conf" || fail 'new node inherited another node port'
if grep -Fq 'c.example:8443' "$is_caddy_conf/c.example.conf"; then
    fail 'new node leaked per-node port'
fi

c_node=$(grep -l 'c.example' "$is_conf_dir"/*.json | head -n1)
: >"$CASE_DIR/manage.log"
main dd "$(basename "$c_node")" >/dev/null 2>&1 || fail 'batch delete failed'
[[ $(grep -c '^restart caddy$' "$CASE_DIR/manage.log") == 1 ]] || fail "expected one Caddy restart, got: $(cat "$CASE_DIR/manage.log")"
CASE

CORE_FILE="$repo_root/src/core.sh" REPO_ROOT="$repo_root" CASE_DIR="$workdir/validation" bash <<'CASE' || exit 1
set -o pipefail
fail() { echo "FAIL(validation): $*" >&2; exit 1; }
source "$CORE_FILE"
is_core_dir=$CASE_DIR/core
is_conf_dir=$CASE_DIR/conf
is_config_json=$CASE_DIR/config.json
is_core_bin=$CASE_DIR/sing-box
is_dont_auto_exit=
is_dont_test_host=1
is_dont_get_ip=1
ip=203.0.113.10
export ip
mkdir -p "$is_conf_dir" "$is_core_dir"
cat >"$is_core_bin" <<'FAKE'
#!/usr/bin/env bash
[[ $1 == check ]] && exit 0
exit 0
FAKE
chmod +x "$is_core_bin"
manage() { :; }
systemctl() { case $1 in is-active) : ;; show) echo 1234 ;; esac; }
sleep() { :; }
node_port_used() { :; }
is_sh_dir=$REPO_ROOT
is_caddy=1
is_caddy_dir=$CASE_DIR/caddy
is_caddyfile=$is_caddy_dir/Caddyfile
is_caddy_conf=$is_caddy_dir/conf.d
is_https_port=443
is_http_port=80
mkdir -p "$is_caddy_dir"

if ( main add wss 'bad host' 11111111-1111-1111-1111-111111111111 /ws-bad >/dev/null 2>&1 ); then
    fail 'invalid host was accepted'
fi
if ( main add wss '../../etc/x' 11111111-1111-1111-1111-111111111111 /ws-evil >/dev/null 2>&1 ); then
    fail 'path-like host was accepted'
fi
shopt -s nullglob
nodes=("$is_conf_dir"/*.json)
sites=("$is_caddy_conf"/*.conf)
shopt -u nullglob
[[ ${#nodes[@]} -eq 0 ]] || fail 'invalid host created node config'
[[ ${#sites[@]} -eq 0 ]] || fail 'invalid host created Caddy site'
CASE

CORE_FILE="$repo_root/src/core.sh" REPO_ROOT="$repo_root" CASE_DIR="$workdir/multipath" bash <<'CASE' || exit 1
set -o pipefail
fail() { echo "FAIL(multipath): $*" >&2; exit 1; }
source "$CORE_FILE"
is_core_dir=$CASE_DIR/core
is_conf_dir=$CASE_DIR/conf
is_config_json=$CASE_DIR/config.json
is_core_bin=$CASE_DIR/sing-box
is_dont_auto_exit=
is_dont_test_host=1
is_dont_get_ip=1
ip=203.0.113.10
export ip
mkdir -p "$is_conf_dir" "$is_core_dir"
cat >"$is_core_bin" <<'FAKE'
#!/usr/bin/env bash
[[ $1 == check ]] && exit 0
exit 0
FAKE
chmod +x "$is_core_bin"
manage() { :; }
systemctl() { case $1 in is-active) : ;; show) echo 1234 ;; esac; }
sleep() { :; }
node_port_used() { :; }
is_sh_dir=$REPO_ROOT
is_caddy=1
is_caddy_dir=$CASE_DIR/caddy
is_caddyfile=$is_caddy_dir/Caddyfile
is_caddy_conf=$is_caddy_dir/conf.d
is_https_port=443
is_http_port=80
mkdir -p "$is_caddy_dir"

main add wss shared.example 11111111-1111-1111-1111-111111111111 /ws-a >/dev/null 2>&1 || fail 'add shared a failed'
unset port
main add wss shared.example 22222222-2222-2222-2222-222222222222 /ws-b >/dev/null 2>&1 || fail 'add shared b failed'
site=$is_caddy_conf/shared.example.conf
[[ -s $site ]] || fail 'shared site missing'
grep -Fq 'reverse_proxy /ws-a 127.0.0.1:' "$site" || fail "shared site missing path a: $(cat "$site")"
grep -Fq 'reverse_proxy /ws-b 127.0.0.1:' "$site" || fail "shared site missing path b: $(cat "$site")"
[[ $(grep -c '^shared.example:443 {' "$site") == 1 ]] || fail "same host/port should share one site block: $(cat "$site")"
node_a=$(grep -l '11111111-1111-1111-1111-111111111111' "$is_conf_dir"/*.json | head -n1)
node_b=$(grep -l '22222222-2222-2222-2222-222222222222' "$is_conf_dir"/*.json | head -n1)

( unset is_config_file; main change "$(basename "$node_a")" path /ws-a2 >/dev/null 2>&1 ) || fail 'change path failed'
grep -Fq 'reverse_proxy /ws-a2 127.0.0.1:' "$site" || fail 'path change not reflected in shared site'
grep -Fq 'reverse_proxy /ws-a ' "$site" && fail 'old path still present after path change'
grep -Fq 'reverse_proxy /ws-b 127.0.0.1:' "$site" || fail 'path change dropped sibling node'

( unset is_config_file; main change "$(basename "$node_a")" port 8443 >/dev/null 2>&1 ) || fail 'change shared port failed'
[[ $(grep -c '^shared.example:443 {' "$site") == 1 && $(grep -c '^shared.example:8443 {' "$site") == 1 ]] || fail "expected two port blocks: $(cat "$site")"
grep -Fq 'reverse_proxy /ws-b 127.0.0.1:' "$site" || fail 'port change dropped sibling path'
grep -Fq 'reverse_proxy /ws-a2 https://' "$site" && fail 'ws node should not use TLS upstream'
grep -Fq 'reverse_proxy /ws-a2 127.0.0.1:' "$site" || fail 'port change dropped changed node path'

( unset is_config_file; main del "$(basename "$node_a")" >/dev/null 2>&1 ) || fail 'delete one shared node failed'
grep -Fq 'reverse_proxy /ws-b 127.0.0.1:' "$site" || fail 'deleting one node removed sibling'
if grep -Fq '/ws-a2' "$site"; then
    fail 'deleted node path still in shared site'
fi
( unset is_config_file; main del "$(basename "$node_b")" >/dev/null 2>&1 ) || fail 'delete last shared node failed'
[[ ! -e $site && ! -e ${site}.add ]] || fail 'deleting last node did not remove host site files'
CASE

CORE_FILE="$repo_root/src/core.sh" REPO_ROOT="$repo_root" CASE_DIR="$workdir/transaction" bash <<'CASE' || exit 1
set -o pipefail
fail() { echo "FAIL(transaction): $*" >&2; exit 1; }
source "$CORE_FILE"
is_core_dir=$CASE_DIR/core
is_conf_dir=$CASE_DIR/conf
is_config_json=$CASE_DIR/config.json
is_core_bin=$CASE_DIR/sing-box
is_caddy_bin=$CASE_DIR/caddy-bin
is_dont_auto_exit=
is_dont_test_host=1
is_dont_get_ip=1
ip=203.0.113.10
export ip
mkdir -p "$is_conf_dir" "$is_core_dir"
cat >"$is_core_bin" <<'FAKE'
#!/usr/bin/env bash
[[ $1 == check ]] && exit 0
exit 0
FAKE
cat >"$is_caddy_bin" <<'FAKE'
#!/usr/bin/env bash
[[ $1 == validate && -f "$CASE_DIR/fail-validate" ]] && exit 1
exit 0
FAKE
chmod +x "$is_core_bin" "$is_caddy_bin"
manage() {
    printf '%s\n' "$*" >>"$CASE_DIR/manage.log"
    if [[ $* == 'restart caddy' && -f $CASE_DIR/fail-restart ]]; then
        rm -f "$CASE_DIR/fail-restart"
        return 1
    fi
    return 0
}
systemctl() { case $1 in is-active) : ;; show) echo 1234 ;; esac; }
sleep() { :; }
node_port_used() { :; }
is_sh_dir=$REPO_ROOT
is_caddy=1
is_caddy_dir=$CASE_DIR/caddy
is_caddyfile=$is_caddy_dir/Caddyfile
is_caddy_conf=$is_caddy_dir/conf.d
is_https_port=443
is_http_port=80
mkdir -p "$is_caddy_dir"

main add wss tx.example 33333333-3333-3333-3333-333333333333 /ws-tx >/dev/null 2>&1 || fail 'initial add failed'
site=$is_caddy_conf/tx.example.conf
node=$(ls "$is_conf_dir"/VMess-WS-TLS-*.json)
meta="$is_conf_dir/.quan-meta/$(basename "$node").meta.json"
grep -Fq 'tx.example:443' "$site" || fail 'initial site port missing'

touch "$CASE_DIR/fail-validate"
if ( unset is_config_file; main change "$(basename "$node")" port 8443 >/dev/null 2>&1 ); then
    fail 'validation failure should reject port change'
fi
rm -f "$CASE_DIR/fail-validate"
grep -Fq 'tx.example:443' "$site" || fail 'validation failure did not restore site file'
grep -Fq 'tx.example:8443' "$site" && fail 'validation failure left new port in site'
grep -Fq '"caddy_https_port": "443"' "$meta" || fail "validation failure did not restore node port metadata: $(cat "$meta")"

touch "$CASE_DIR/fail-restart"
if ( unset is_config_file; main change "$(basename "$node")" port 9443 >/dev/null 2>&1 ); then
    fail 'restart failure should reject port change'
fi
rm -f "$CASE_DIR/fail-restart"
grep -Fq 'tx.example:443' "$site" || fail 'restart failure did not restore site file'
grep -Fq 'tx.example:9443' "$site" && fail 'restart failure left new port in site'
grep -Fq '"caddy_https_port": "443"' "$meta" || fail "restart failure did not restore node port metadata: $(cat "$meta")"
[[ $(grep -c '^restart caddy$' "$CASE_DIR/manage.log") -ge 2 ]] || fail 'restart failure should attempt to restore Caddy service'

rm -f "$site" "${site}.add"
printf 'orphan.example:443 {\n    respond 404\n}\n' >"$is_caddy_conf/orphan.example.conf"
( unset is_config_file; main fix-caddyfile >/dev/null 2>&1 ) || fail 'fix-caddyfile failed'
grep -Fq 'reverse_proxy /ws-tx 127.0.0.1:' "$site" || fail 'fix-caddyfile did not rebuild site file'
[[ ! -e $is_caddy_conf/orphan.example.conf ]] || fail 'fix-caddyfile did not remove stale host site'
grep -Fq 'https_port 443' "$is_caddyfile" || fail 'fix-caddyfile did not rebuild Caddyfile'
CASE
