#!/usr/bin/env bash
set -o pipefail

. "$(dirname "$0")/tests-common.sh"
init_test_env

# External-frontend h2 nodes never write or restart Caddy; share links stay on 443.
CORE_FILE="$repo_root/src/core.sh" REPO_ROOT="$repo_root" CASE_DIR="$workdir/h2" bash <<'CASE' || exit 1
set -o pipefail
. "$REPO_ROOT/tests-common.sh"
fail() { echo "FAIL(h2): $*" >&2; exit 1; }
source "$CORE_FILE"
is_core_dir=$CASE_DIR/core
is_conf_dir=$CASE_DIR/conf
is_config_json=$CASE_DIR/config.json
is_core_bin=$CASE_DIR/sing-box
is_dont_auto_exit=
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
install_fake_caddy "$CASE_DIR/bin" "$CASE_DIR/caddy.log"
export PATH="$CASE_DIR/bin:$PATH"
: >"$CASE_DIR/caddy.log"
: >"$CASE_DIR/manage.log"
: >"$CASE_DIR/sys.log"
manage() { printf '%s\n' "$*" >>"$CASE_DIR/manage.log"; }
systemctl() {
    printf '%s\n' "$*" >>"$CASE_DIR/sys.log"
    case $1 in is-active) : ;; show) echo 1234 ;; esac
}
sleep() { :; }
node_port_used() { :; }
get_port() { tmp_port=44444; }
is_sh_dir=$REPO_ROOT

main add h2 h2.example 44444444-4444-4444-4444-444444444444 /h2p >/dev/null 2>&1 || fail 'h2 node add failed'
node=$is_conf_dir/VMess-HTTP2-TLS-44444.json
jq -e '.inbounds[0].listen == "127.0.0.1" and .inbounds[0].listen_port == 44444 and .inbounds[0].tls.enabled == true and .inbounds[0].transport.type == "http" and .inbounds[0].transport.path == "/h2p" and .inbounds[0].transport.headers.host == "h2.example"' "$node" >/dev/null || fail 'h2 node must listen on loopback with TLS enabled'
[[ ! -s $CASE_DIR/caddy.log ]] || fail "h2 add invoked Caddy: $(<"$CASE_DIR/caddy.log")"
! grep -Fiq caddy "$CASE_DIR/manage.log" || fail 'h2 add issued a Caddy service action'
! grep -Fiq caddy "$CASE_DIR/sys.log" || fail 'h2 add queried a Caddy service'
info_out=$(main info VMess-HTTP2-TLS-44444.json 2>&1) || fail 'h2 info failed'
[[ $info_out == *'外部前置：请自行维护 Caddy 与域名解析'* ]] || fail "h2 info missing external-frontend notice: $info_out"
vmess_url=$(sed -n 's/.*\(vmess:\/\/[A-Za-z0-9=]*\).*/\1/p' <<<"$info_out" | head -n1)
[[ $vmess_url ]] || fail 'info did not print a vmess share link'
[[ $(printf '%s' "${vmess_url#vmess://}" | base64 -d | jq -r .port) == 443 ]] || fail 'domain node share link must use fixed port 443'
CASE

# Invalid host values are rejected before any node state is written.
CORE_FILE="$repo_root/src/core.sh" REPO_ROOT="$repo_root" CASE_DIR="$workdir/validation" bash <<'CASE' || exit 1
set -o pipefail
fail() { echo "FAIL(validation): $*" >&2; exit 1; }
source "$CORE_FILE"
is_core_dir=$CASE_DIR/core
is_conf_dir=$CASE_DIR/conf
is_config_json=$CASE_DIR/config.json
is_core_bin=$CASE_DIR/sing-box
is_dont_auto_exit=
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

if ( main add wss 'bad host' 11111111-1111-1111-1111-111111111111 /ws-bad >/dev/null 2>&1 ); then
    fail 'invalid host was accepted'
fi
if ( main add wss '../../etc/x' 11111111-1111-1111-1111-111111111111 /ws-evil >/dev/null 2>&1 ); then
    fail 'path-like host was accepted'
fi
shopt -s nullglob
nodes=("$is_conf_dir"/*.json)
shopt -u nullglob
[[ ${#nodes[@]} -eq 0 ]] || fail 'invalid host created node config'
CASE
