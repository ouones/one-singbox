caddy_write_atomic() {
    local target=$1 tmp
    tmp=$(mktemp "${target}.XXXXXX") || return 1
    if ! cat >"$tmp"; then
        rm -f "$tmp"
        return 1
    fi
    chmod 644 "$tmp" 2>/dev/null || :
    if ! mv -f "$tmp" "$target"; then
        rm -f "$tmp"
        return 1
    fi
    return 0
}

caddy_tx_begin() {
    caddy_tx_dir=
    mkdir -p "$is_caddy_dir" || return 1
    caddy_tx_dir=$(mktemp -d "${is_caddy_dir%/}/.caddy-tx.XXXXXX") || return 1
    mkdir -p "$caddy_tx_dir/files" || {
        rm -rf "$caddy_tx_dir"
        caddy_tx_dir=
        return 1
    }
    if [[ -f $is_caddyfile ]]; then
        cp -p "$is_caddyfile" "$caddy_tx_dir/files/Caddyfile" || {
            rm -rf "$caddy_tx_dir"
            caddy_tx_dir=
            return 1
        }
    fi
    if [[ -d $is_caddy_conf ]]; then
        cp -Rp "$is_caddy_conf" "$caddy_tx_dir/files/conf" || {
            rm -rf "$caddy_tx_dir"
            caddy_tx_dir=
            return 1
        }
    fi
    if [[ -d $is_conf_dir/.quan-meta ]]; then
        cp -Rp "$is_conf_dir/.quan-meta" "$caddy_tx_dir/files/meta" || {
            rm -rf "$caddy_tx_dir"
            caddy_tx_dir=
            return 1
        }
    fi
    return 0
}

caddy_tx_restore() {
    [[ $caddy_tx_dir && -d $caddy_tx_dir ]] || return 1
    rm -f "$is_caddyfile"
    if [[ -f $caddy_tx_dir/files/Caddyfile ]]; then
        cp -p "$caddy_tx_dir/files/Caddyfile" "$is_caddyfile" || return 1
    fi
    rm -rf "$is_caddy_conf"
    if [[ -d $caddy_tx_dir/files/conf ]]; then
        mkdir -p "$(dirname "$is_caddy_conf")" || return 1
        cp -Rp "$caddy_tx_dir/files/conf" "$is_caddy_conf" || return 1
    fi
    rm -rf "$is_conf_dir/.quan-meta"
    if [[ -d $caddy_tx_dir/files/meta ]]; then
        cp -Rp "$caddy_tx_dir/files/meta" "$is_conf_dir/.quan-meta" || return 1
    fi
    return 0
}

caddy_tx_cleanup() {
    if [[ $caddy_tx_dir ]]; then
        rm -rf "$caddy_tx_dir"
        caddy_tx_dir=
    fi
}

caddy_validate_candidate() {
    [[ -x $is_caddy_bin ]] || return 0
    "$is_caddy_bin" validate --config "$is_caddyfile" --adapter caddyfile >/dev/null 2>&1
}

caddy_apply_restart() {
    local context=$1 rollback_status=0
    if ! caddy_validate_candidate; then
        caddy_tx_restore
        caddy_tx_cleanup
        err "${context}：Caddy 配置校验失败，已恢复原配置."
        return 1
    fi
    if ! manage restart caddy; then
        caddy_tx_restore
        manage restart caddy >/dev/null 2>&1 || rollback_status=1
        caddy_tx_cleanup
        if ((rollback_status == 0)); then
            err "${context}，但 Caddy 服务重启失败，已恢复原配置并恢复 Caddy 服务."
        else
            err "${context}，但 Caddy 服务重启失败，已恢复原配置，但 Caddy 服务恢复失败，请手动检查."
        fi
        return 1
    fi
    caddy_tx_cleanup
    return 0
}

caddy_sync_host_site() {
    local site_host=$1
    local site_file=$is_caddy_conf/${site_host}.conf
    local add_file=${site_file}.add
    local legacy_port= cfg file host_val transport path listen_port tls_enabled kind port entry content=
    local -a ports=() sorted_ports=() legacy_ports=()
    local -A port_entries=()

    if [[ -f $site_file ]]; then
        mapfile -t legacy_ports < <(grep -E -o "^${site_host}:[1-9][0-9]+" "$site_file" | sed 's/.*://' | sort -u)
        ((${#legacy_ports[@]} == 1)) && legacy_port=${legacy_ports[0]}
    fi

    shopt -s nullglob
    for file in "$is_conf_dir"/*.json; do
        cfg=${file##*/}
        [[ $cfg == relay-*.json || $cfg =~ dynamic-port-.*-link ]] && continue
        IFS=$'\t' read -r host_val transport path listen_port tls_enabled < <(jq -r '
            .inbounds[0] as $i
            | [($i.transport.headers.host // ""), ($i.transport.type // ""), ($i.transport.path // ""), (($i.listen_port // "") | tostring), (($i.tls.enabled // false) | tostring)]
            | @tsv' "$file" 2>/dev/null) || continue
        [[ $host_val == "$site_host" && $listen_port ]] || continue
        case $transport in
        ws | httpupgrade) kind=plain ;;
        http)
            if [[ $tls_enabled == true ]]; then
                kind=h2
            else
                kind=plain
            fi
            ;;
        *) continue ;;
        esac
        [[ $path ]] || continue
        port=$(meta_get "$cfg" '.caddy_https_port')
        if [[ ! $port =~ ^[1-9][0-9]*$ ]]; then
            port=$legacy_port
            [[ $port ]] || port=$is_https_port
            meta_set "$cfg" caddy_https_port "$port" || {
                shopt -u nullglob
                return 1
            }
        fi
        if [[ -z ${port_entries[$port]+set} ]]; then
            ports+=("$port")
            port_entries[$port]=
        fi
        if [[ $kind == h2 ]]; then
            entry="    reverse_proxy ${path} https://127.0.0.1:${listen_port} {
        transport http {
            tls_insecure_skip_verify
        }
    }"
        else
            entry="    reverse_proxy ${path} 127.0.0.1:${listen_port}"
        fi
        port_entries[$port]+="${entry}"$'\n'
    done
    shopt -u nullglob

    if ((${#ports[@]} == 0)); then
        rm -f "$site_file" "$add_file"
        return 0
    fi
    mapfile -t sorted_ports < <(printf '%s\n' "${ports[@]}" | sort -n)
    for port in "${sorted_ports[@]}"; do
        content+="${site_host}:${port} {"$'\n'
        content+="${port_entries[$port]}"
        content+="    import ${add_file}"$'\n'
        content+="}"$'\n'
    done
    mkdir -p "$is_caddy_conf" || return 1
    caddy_write_atomic "$site_file" <<<"$content" || return 1
    if [[ ! -f $add_file ]]; then
        caddy_write_atomic "$add_file" <<<"# see https://github.com/ouones/one-singbox/blob/main/docs/usage.md" || return 1
    fi
    return 0
}

caddy_sync_all_sites() {
    local file h
    local -A hosts=()
    shopt -s nullglob
    for file in "$is_conf_dir"/*.json; do
        h=$(jq -r '.inbounds[0].transport.headers.host // empty' "$file" 2>/dev/null)
        [[ $h ]] && hosts[$h]=1
    done
    for file in "$is_caddy_conf"/*.conf; do
        h=${file##*/}
        h=${h%.conf}
        [[ $h ]] && hosts[$h]=1
    done
    shopt -u nullglob
    for h in "${!hosts[@]}"; do
        caddy_sync_host_site "$h" || return 1
    done
    return 0
}

caddy_config() {
    case $1 in
    new)
        mkdir -p "$is_caddy_dir" "$is_caddy_dir/sites" "$is_caddy_conf" || return 1
        caddy_write_atomic "$is_caddyfile" <<EOF
# don't edit this file #
# for more info, see https://github.com/ouones/one-singbox/blob/main/docs/usage.md
# 不要编辑这个文件 #
# 更多相关请阅读此文章: https://github.com/ouones/one-singbox/blob/main/docs/usage.md
# https://caddyserver.com/docs/caddyfile/options
{
  admin off
  http_port $is_http_port
  https_port $is_https_port
}
import $is_caddy_conf/*.conf
import $is_caddy_dir/sites/*.conf
EOF
        ;;
    proxy)
        is_caddy_site_file=$is_caddy_conf/${host}.conf
        caddy_write_atomic "${is_caddy_site_file}.add" <<<"
reverse_proxy https://$proxy_site {
        header_up Host {upstream_hostport}
}" || return 1
        ;;
    *)
        caddy_sync_host_site "$host"
        ;;
    esac
}
