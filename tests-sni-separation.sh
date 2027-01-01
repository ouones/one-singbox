#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd "$(dirname "$0")" && pwd)
workdir=$(mktemp -d)
cleanup() { rm -rf "$workdir"; }
trap cleanup EXIT

fake_bin="$workdir/bin"
mkdir -p "$fake_bin"
for command in apt-get systemctl caddy rc-service openssl wget; do
    cat >"$fake_bin/$command" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "$fake_bin/$command"
done
PATH="$fake_bin:$PATH"
export PATH

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

for module in sni-probe sni-check sni-selection; do
    [[ -f "$repo_root/src/$module.sh" ]] || fail "missing SNI module: src/$module.sh"
done

source "$repo_root/src/core.sh"

is_sh_dir=$repo_root
is_core_dir="$workdir/core"
is_conf_dir="$workdir/conf"
is_config_json="$workdir/config.json"
is_core_ver=1.14.0
mkdir -p "$is_core_dir" "$is_conf_dir/.quan-meta"

# Selection receives screened candidates through one replaceable adapter. The
# strategy must keep local candidates ahead of the global fallback pool.
sni_location_region() { printf 'us\n'; }
sni_fast_screen_pool() {
    local host
    for host in "$@"; do
        case $SELECTION_MODE:$host in
        local:www.ufl.edu) printf '12 %s\n' "$host" ;;
        global:www.kit.edu) printf '5 %s\n' "$host" ;;
        esac
    done
}
sni_pick_random() { printf '%s\n' "$1"; }

SELECTION_MODE=local
picked=$(sni_select_auto)
[[ $picked == www.ufl.edu ]] || fail "local candidate did not win before global fallback: $picked"

SELECTION_MODE=global
picked=$(sni_select_auto)
[[ $picked == www.kit.edu ]] || fail "global fallback was not selected after local failure: $picked"

SELECTION_MODE=static
picked=$(sni_select_auto)
[[ $picked == www.ufl.edu ]] || fail "static fallback did not preserve pool order: $picked"

# Local fast screening accepts independent TLS and edge adapters. The real
# external commands deliberately fail in this test; each adapter must be
# replaceable without changing the screening implementation.
_sni_openssl_tls13_h2() { printf 'Protocol  : TLSv1.3\nALPN protocol: h2\n'; }
_sni_wget_head() { printf 'HTTP/1.1 200 OK\nServer: nginx\n'; }
_sni_wget_max_redirect=1
tls_detail=$(sni_probe_tls13_h2_detail example.com)
[[ $tls_detail == 'ok '* ]] || fail "TLS adapter replacement did not reach the parser: $tls_detail"
edge_detail=$(sni_probe_edge_detail example.com)
[[ $edge_detail == ok ]] || fail "HEAD adapter replacement did not reach the edge parser: $edge_detail"
screened=$(sni_local_fast_screen example.com)
[[ $screened =~ ^[0-9]+$ ]] || fail "local fast screen did not combine probe adapters: $screened"
sni_probe_edge_detail() { printf 'edge Cloudflare\n'; }
if sni_local_fast_screen example.com >/dev/null; then
    fail "local fast screen accepted a public edge adapter result"
fi

# The quad check accepts an independently replaceable Globalping adapter and
# retains the existing graceful degradation when mainland probes fail.
sni_probe_edge_detail() { printf 'ok\n'; }
sni_globalping_measure_cn() {
    if [[ ${GLOBALPING_MODE:-ok} == fail ]]; then
        return 1
    fi
    printf '%s\n' '{"results":[{"result":{"status":"finished","statusCode":200,"resolvedAddress":"203.0.113.5"}}]}'
}
sni_http_get() {
    [[ $1 == https://ipinfo.io/*/country ]] || fail "unexpected HTTP adapter request: $1"
    printf 'US\n'
}

output=$(main sni-check example.com) || fail "quad check failed with healthy adapters"
[[ $output == *'体检结论: 通过'* ]] || fail "quad check did not report a healthy result"

GLOBALPING_MODE=fail
output=$(main sni-check example.com) || fail "quad check did not degrade after Globalping failure"
[[ $output == *'国内探针暂跳过'* ]] || fail "quad check omitted the mainland probe degradation note"

echo 'PASS: tests-sni-separation'
