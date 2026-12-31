#!/usr/bin/env bash
# Shared scaffolding for offline regression tests (sourced by tests-*.sh).

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

# Sets repo_root and an isolated workdir removed on exit.
init_test_env() {
    repo_root=$(cd "$(dirname "$0")" && pwd)
    workdir=$(mktemp -d)
    trap 'rm -rf "$workdir"' EXIT
}

# Installs a copy of the repo entry script and src tree under an isolated root.
setup_entry_install() {
    local src_root=$1 root=$2 bin_dir=$3
    local sh_dir="$root/etc/sing-box/sh"
    local entry="$sh_dir/sing-box.sh"

    mkdir -p "$sh_dir/src" "$root/etc/sing-box/bin" "$root/etc/sing-box/conf/.quan-meta" \
        "$root/usr/local/bin" "$root/var/log/sing-box" "$bin_dir"
    cp -R "$src_root/src/." "$sh_dir/src/"
    cp "$src_root/sing-box.sh" "$entry"
    sed -i "s|^\. /etc/sing-box/sh/src/init.sh$|. $sh_dir/src/init.sh|" "$entry"
    sed -i \
        -e "s|^is_core_dir=/etc/|is_core_dir=$root/etc/|" \
        -e "s|^is_log_dir=/var/log/|is_log_dir=$root/var/log/|" \
        -e "s|^is_sh_bin=/usr/local/bin/|is_sh_bin=$root/usr/local/bin/|" \
        -e "s|^is_caddy_dir=/etc/caddy$|is_caddy_dir=$root/etc/caddy|" \
        "$sh_dir/src/init.sh"
    chmod +x "$entry"
}

# Standard fixture preamble for inline CASE scripts that source src/core.sh.
init_core_case() {
    case_dir=$(mktemp -d)
    trap 'rm -rf "$case_dir"' EXIT
    is_core_dir=$case_dir/core
    is_conf_dir=$case_dir/conf
    is_core_bin=/bin/true
    mkdir -p "$is_core_dir" "$is_conf_dir"
}
