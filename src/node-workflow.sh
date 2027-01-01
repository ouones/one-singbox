#!/usr/bin/env bash
# Node workflow: protocol selection, forms, lifecycle operations, and node menu.
#
# This module is loaded by src/core.sh, but keeps the node workflow at a seam
# that can also be sourced directly by focused workflow tests. Its collaborators
# (configuration transactions, menu adapters, and node helpers) remain injected
# through the existing shell functions and globals.

# Protocol-specific form selectors stay with the node workflow so both the
# command-line and menu paths share the same defaults and cancel semantics.
select_ss_method() {
    local status previous_default=${is_default_arg-} had_default=${is_default_arg+x}
    is_default_arg=$is_random_ss_method
    menu_select parent ss_method "\n选择加密方式:\n" "${ss_method_list[@]}"
    status=$?
    if [[ $had_default ]]; then
        is_default_arg=$previous_default
    else
        unset is_default_arg
    fi
    return "$status"
}

select_snell_mode() {
    local prompt=$1 status
    menu_select parent is_new_snell_mode "$prompt" \
        "default（默认，推荐）" "unshaped（减少填充）" "unsafe-raw（裸传输，仅可信线路）"
    status=$?
    [[ $status == 0 ]] || return "$status"
    case $is_new_snell_mode in
    default*) is_new_snell_mode=default ;;
    unshaped*) is_new_snell_mode=unshaped ;;
    unsafe-raw*) is_new_snell_mode=unsafe-raw ;;
    esac
    return 0
}

select_snell_obfs_mode() {
    local prompt=$1 status
    menu_select parent is_new_snell_obfs_mode "$prompt" "none（不混淆）" "http（HTTP 混淆）"
    status=$?
    [[ $status == 0 ]] || return "$status"
    case $is_new_snell_obfs_mode in
    none*) is_new_snell_obfs_mode=none ;;
    http*) is_new_snell_obfs_mode=http ;;
    esac
    return 0
}

# --- extracted from src/core.sh lines 546-699 ---
current_outbound_mode_display() {
    local cfg=$1 mode mode_label name server port tls_enabled insecure tls_status=
    [[ $cfg ]] || {
        printf '%s\n' 未设置
        return
    }
    mode=$(meta_get "$cfg" '.outbound_mode')
    [[ $mode ]] || mode="V4优先"
    mode_label=$(outbound_mode_display_name "$mode")
    if [[ $mode == 'SS 出站' || $mode == 'VLESS 出站' ]]; then
        if [[ $mode == 'VLESS 出站' ]]; then
            tls_enabled=$(meta_get "$cfg" '.outbound_proxy.config.tls.enabled')
            if [[ $tls_enabled == true ]]; then
                insecure=$(meta_get "$cfg" '.outbound_proxy.config.tls.insecure')
                if [[ $insecure == true ]]; then
                    tls_status='，跳过 TLS 证书校验'
                else
                    tls_status='，校验 TLS 证书'
                fi
            fi
        fi
        name=$(meta_get "$cfg" '.outbound_proxy.name')
        [[ $name ]] && {
            printf '%s\n' "$mode_label ($name)$tls_status"
            return
        }
        if [[ $mode == 'SS 出站' ]]; then
            name=$(meta_get "$cfg" '.outbound_ss_name')
            [[ $name ]] && {
                printf '%s\n' "$mode_label ($name)"
                return
            }
        fi
        server=$(meta_get "$cfg" '.outbound_proxy.config.server')
        port=$(meta_get "$cfg" '.outbound_proxy.config.server_port')
        if [[ $mode == 'SS 出站' ]]; then
            [[ ! $server ]] && server=$(meta_get "$cfg" '.outbound_ss_server')
            [[ ! $port ]] && port=$(meta_get "$cfg" '.outbound_ss_port')
        fi
        [[ $server == *:* && $server != \[*\] ]] && server="[$server]"
        [[ $server && $port ]] && {
            printf '%s\n' "$mode_label ($server:$port)$tls_status"
            return
        }
    fi
    printf '%s\n' "$mode_label${tls_status:-}"
}

# Read one proxy share link for the exit-mode page. A malformed link is
# re-prompted instead of dropping back to the node menu, an empty reply reuses
# the cached proxy when one exists, and 0/q return the caller to the exit-mode
# selection (exit code 2).
read_proxy_link() {
    local out_var=$1 proxy_type=$2 label=$3 can_reuse=$4
    local IFS= link= link_prompt= parse_error= result=
    if [[ $can_reuse == 1 ]]; then
        link_prompt="请输入 $label 分享链接 (回车保留当前配置；输入内容隐藏):"
    else
        link_prompt="请输入 $label 分享链接 (输入内容隐藏):"
    fi
    form_cancel_tip
    while :; do
        echo -ne "$link_prompt"
        form_read -rs link || { err "未收到 $label 分享链接，已取消当前操作。"; return 1; }
        echo
        case $link in
        0 | q | Q)
            printf -v "$out_var" '%s' ''
            return 2
            ;;
        '')
            if [[ $can_reuse == 1 ]]; then
                printf -v "$out_var" '%s' ''
                return 0
            fi
            msg "$is_err 没有可复用的 $label 配置，请粘贴 $label 分享链接（输入 0 返回选择节点出站方式）。"
            continue
            ;;
        esac
        if parse_share_link "$link" result "$proxy_type"; then
            msg "已接收分享链接（输入内容已隐藏）。"
            printf -v "$out_var" '%s' "$result"
            return 0
        fi
        parse_error=$(jq -r '.error // empty' <<<"$result" 2>/dev/null)
        if [[ ! $parse_error && $proxy_type == ss ]]; then
            parse_error='SS 链接格式或参数无效，请检查地址、端口和加密方式.'
        elif [[ ! $parse_error ]]; then
            parse_error='VLESS 链接格式或参数无效'
        fi
        msg "$is_err $parse_error"
        msg "可重新粘贴 $label 分享链接，或输入 0 返回选择节点出站方式。"
    done
}

edit_node_outbound_mode() {
    local metadata_file proxy_config= proxy_name= proxy_json= proxy_result= current_proxy_type outbound_status link_status
    local can_reuse= link_used=
    while :; do
        printf '\n当前节点出站方式: %s\n' "$(current_outbound_mode_display "$is_config_file")"
        msg "直连可选 IPv6 优先、IPv4 优先、仅 IPv4 或仅 IPv6；代理出站可选 Shadowsocks 或 VLESS。"
        menu_select parent is_outbound_mode "\n选择节点出站方式:\n" "IPv6 优先" "IPv4 优先" "仅 IPv4" "仅 IPv6" "Shadowsocks 代理出站" "VLESS 代理出站"
        outbound_status=$?
        [[ $outbound_status == 2 ]] && return 2
        [[ $outbound_status == 0 ]] || return 1
        case $is_outbound_mode in
        'IPv6 优先') is_outbound_mode='V6优先' ;;
        'IPv4 优先') is_outbound_mode='V4优先' ;;
        '仅 IPv4') is_outbound_mode='仅V4' ;;
        '仅 IPv6') is_outbound_mode='仅V6' ;;
        'Shadowsocks 代理出站') is_outbound_mode='SS 出站' ;;
        'VLESS 代理出站') is_outbound_mode='VLESS 出站' ;;
        esac
        proxy_config=
        proxy_name=
        link_used=
        if [[ $is_outbound_mode == 'SS 出站' || $is_outbound_mode == 'VLESS 出站' ]]; then
            proxy_json=
            metadata_file=$(meta_file "$is_config_file")
            if outbound_proxy_from_metadata "$is_config_file" "$metadata_file"; then
                proxy_json=$outbound_proxy_json
            fi
            current_proxy_type=$(jq -r '.config.type // empty' <<<"$proxy_json" 2>/dev/null)
            if [[ $is_outbound_mode == 'SS 出站' ]]; then
                can_reuse=
                [[ $current_proxy_type == shadowsocks ]] && can_reuse=1
                read_proxy_link proxy_result ss Shadowsocks "$can_reuse"
                link_status=$?
            else
                can_reuse=
                [[ $current_proxy_type == vless ]] && can_reuse=1
                read_proxy_link proxy_result vless VLESS "$can_reuse"
                link_status=$?
            fi
            if [[ $link_status == 2 ]]; then
                msg "\n已返回选择节点出站方式。\n"
                continue
            fi
            [[ $link_status == 0 ]] || return 1
            if [[ $proxy_result ]]; then
                link_used=1
                proxy_config=$(jq -c '.config' <<<"$proxy_result") || return 1
                proxy_name=$(jq -r '.name' <<<"$proxy_result") || return 1
            fi
        fi
        apply_node_outbound_mode "$is_config_file" "$is_outbound_mode" "$proxy_config" "$proxy_name" || { err "$outbound_apply_error"; return 1; }
        msg_outbound_mode_display "配置已应用:" "$is_config_file"
        return 0
    done
}


# create file
# --- extracted from src/core.sh lines 701-1457 ---
create() {
    case $1 in
    server)
        local previous_config_file is_snell_tmp_file node_migration_applied new_node_lock new_node_transport lifecycle_metadata_json
        [[ $is_change ]] && previous_config_file=$is_config_file
        is_tls=none
        get new
        # listen
        is_listen='listen: "::"'
        [[ $is_change && $is_listen_addr && ! $host ]] && is_listen="listen: $(jq -Rn --arg addr "$is_listen_addr" '$addr')"
        # file name: protocol + port
        is_config_name=${2}-${port}.json
        [[ ${2,,} == snell ]] && is_config_name=snell-${port}.json
        [[ $host ]] && is_listen='listen: "127.0.0.1"'
        is_json_file=$is_conf_dir/$is_config_name
        [[ ${2,,} == *reality* && ! $is_servername ]] && is_servername=$(sni_select_auto)
        # get json
        [[ $is_change || ! $json_str ]] && get protocol "$2"
        [[ $net == "reality" ]] && is_add_public_key=",outbounds:[{type:\"direct\"},{tag:\"public_key_$is_public_key\",type:\"direct\"}]"
        if [[ ${2,,} == snell ]]; then
            if [[ $snell_version == 6 ]]; then
                is_new_json=$(jq -n \
                    --arg tag "$is_config_name" \
                    --argjson port "$port" \
                    --arg psk "$snell_psk" \
                    --arg mode "$snell_mode" \
                    --argjson version 6 \
                    '{inbounds:[{tag:$tag,type:"snell",listen:"::",listen_port:$port,version:$version,psk:$psk,mode:$mode}]}')
            else
                is_new_json=$(jq -n \
                    --arg tag "$is_config_name" \
                    --argjson port "$port" \
                    --arg psk "$snell_psk" \
                    --arg obfs_mode "$snell_obfs_mode" \
                    --argjson version 5 \
                    '{inbounds:[{tag:$tag,type:"snell",listen:"::",listen_port:$port,version:$version,psk:$psk,obfs_mode:$obfs_mode}]}')
            fi
            is_snell_tmp_file=$(mktemp "$is_conf_dir/.snell-XXXXXX") || { err "无法创建 Snell 临时配置文件."; return 1; }
            printf '%s\n' "$is_new_json" >"$is_snell_tmp_file"
            if ! "$is_core_bin" check -c "$is_snell_tmp_file" &>/dev/null; then
                rm -f "$is_snell_tmp_file"
                err "Snell 配置校验失败."
                return 1
            fi
        else
            is_new_json=$(jq "{inbounds:[{tag:\"$is_config_name\",type:\"$is_protocol\",$is_listen,listen_port:$port,$json_str}]$is_add_public_key}" <<<{})
        fi
        [[ $is_test_json ]] && {
            [[ $is_snell_tmp_file ]] && rm -f "$is_snell_tmp_file"
            return
        }
        # only show json, dont save to file.
        [[ $is_gen ]] && {
            [[ $is_snell_tmp_file ]] && rm -f "$is_snell_tmp_file"
            msg
            jq <<<"$is_new_json"
            msg
            return
        }
        if [[ ! $previous_config_file ]]; then
            lifecycle_metadata_json=$(jq -cn \
                --arg node_name "${is_custom_node_name:-}" \
                --arg note "${is_custom_node_note:-}" \
                '{outbound_mode:"V4优先"}
                | if ($node_name | length) > 0 then .node_name = $node_name else . end
                | if ($note | length) > 0 then .note = $note else . end') || {
                [[ $is_snell_tmp_file ]] && rm -f "$is_snell_tmp_file"
                err "无法构造节点元数据."
                return 1
            }
        fi
        node_migration_applied=
        shared_config_lock || { err "${shared_config_error:-无法获取公共配置锁}"; return 1; }
        new_node_lock=1
        if [[ ! $is_change || ! $previous_config_file ]]; then
            if [[ ${2,,} != snell ]]; then
                is_used_port=
                if [[ $(node_port_used "$port" "$is_new_protocol") ]]; then
                    shared_config_unlock
                    err "无法使用 ($port) 端口"
                    return 1
                fi
            fi
        fi
        new_node_transport=$(node_protocol_transport "$is_new_protocol")
        if config_port_used "$port" "$previous_config_file" "$new_node_transport"; then
            shared_config_unlock
            err "节点监听端口 ($port) 已被现有配置占用"
            return 1
        fi
        if [[ $is_change && $previous_config_file ]]; then
            [[ $is_snell_tmp_file ]] && rm -f "$is_snell_tmp_file"
            apply_node_config_lifecycle replace "$previous_config_file" "$is_config_name" "$is_new_json" || {
                shared_config_unlock
                err "$node_lifecycle_error"
                return 1
            }
            node_migration_applied=1
            is_config_file=$is_config_name
            msg "\n节点配置已应用: $(_green "$is_config_name")\n"
        else
            [[ $is_snell_tmp_file ]] && rm -f "$is_snell_tmp_file"
            apply_node_config_lifecycle add "" "$is_config_name" "$is_new_json" "$lifecycle_metadata_json" || {
                shared_config_unlock
                err "$node_lifecycle_error"
                return 1
            }
            node_migration_applied=1
        fi
        [[ $is_config_name ]] && is_config_file=$is_config_name
        [[ $is_change && $previous_config_file && $previous_config_file != "$is_config_name" ]] && msg "\n配置文件修改成功: $(_green "$previous_config_file") -> $(_green "$is_config_name")\n"
        if [[ ! $node_migration_applied ]]; then
            sync_runtime_node_outbound_modes "$is_config_json" "$is_config_json" "$is_conf_dir" 1 || {
                [[ ! $is_change ]] && rm -f "$is_json_file" "$is_conf_dir/.quan-meta/$is_config_name.meta.json"
                [[ $new_node_lock ]] && shared_config_unlock
                err "节点代理路由同步失败: ${runtime_sync_error:-未知错误}"
                return 1
            }
        fi
        [[ $new_node_lock ]] && shared_config_unlock
        # caddy auto tls
        if [[ $is_caddy && $host && ! $is_no_auto_tls ]]; then
            create caddy "$net" || return $?
        fi
        # restart core
        if [[ ! $node_migration_applied ]]; then
            manage_restart_checked "" "节点配置已保存" || return 1
        fi
        return 0
        ;;
    client)
        is_tls=tls
        is_client=1
        get info "$2"
        [[ ! $is_client_id_json ]] && { err "($is_config_name) 不支持生成客户端配置."; return 1; }
        is_new_json=$(jq --arg tag "$is_config_name" --arg proto "$is_protocol" "{outbounds:[{tag:\$tag,protocol:\$proto,$is_client_id_json,$is_stream}]}" <<<{})
        msg
        jq <<<"$is_new_json"
        msg
        ;;
    caddy)
        create_caddy_config "$2" || return $?
        ;;
    config.json)
        rebuild_runtime_config
        ;;
    esac
}

# change config file
change() {
    local change_choice_status change_info_status change_sub_status ss_method_status snell_status
    local change_choice_from_menu= change_node_picked= is_entry_addr_reset=
    is_change=1
    is_dont_show_info=1
    is_auto=
    is_new_servername=
    if [[ $2 ]]; then
        case ${2,,} in
        full)
            is_change_id=full
            ;;
        new)
            is_change_id=0
            ;;
        port)
            is_change_id=1
            ;;
        host)
            is_change_id=2
            ;;
        path)
            is_change_id=3
            ;;
        pass | passwd | password)
            is_change_id=4
            ;;
        id | uuid)
            is_change_id=5
            ;;
        ssm | method | ss-method | ss_method)
            is_change_id=6
            ;;
        dda | door-addr | door_addr)
            is_change_id=7
            ;;
        ddp | door-port | door_port)
            is_change_id=8
            ;;
        key | publickey | privatekey)
            is_change_id=9
            ;;
        sni | servername | servernames)
            is_change_id=10
            ;;
        web | proxy-site)
            is_change_id=11
            ;;
        name | rename)
            is_change_id=13
            ;;
        outbound | outbound-mode)
            is_change_id=14
            ;;
        entry | entry-addr | entry_addr | addr)
            is_change_id=15
            ;;
        link | url)
            is_change_id=16
            ;;
        psk | snell-psk)
            is_change_id=17
            ;;
        snell-version | version)
            is_change_id=18
            ;;
        obfs | obfs-mode | obfs_mode)
            is_change_id=19
            ;;
        mode | snell-mode)
            is_change_id=20
            ;;
        note)
            is_change_id=21
            ;;
        *)
            [[ $is_try_change ]] && return
            err "无法识别 ($2) 更改类型."
            return 1
            ;;
        esac
    fi
    [[ $is_try_change ]] && return
    # 从哪里来就回哪里去：选择修改项按 0 退回选择节点，子选择页按 0 退回选择修改项。
    [[ $is_change_id ]] || change_choice_from_menu=1
    while :; do
        is_node_picked_by_menu=
        [[ $is_dont_auto_exit ]] && {
            get info "$1"
            change_info_status=$?
        } || {
            [[ $is_change_id ]] && {
                if [[ $is_change_id == 'full' ]]; then
                    [[ $3 ]] && is_change_msg="更改多个参数" || is_change_msg=
                else
                    is_change_msg=${change_labels[$is_change_id]}
                fi
                if [[ $is_change_msg ]]; then
                    _green "\n快速执行: $is_change_msg"
                fi
            }
            info "$1"
            change_info_status=$?
            if [[ $is_auto_get_config ]]; then
                msg "\n自动选择: $is_config_file"
            fi
        }
        change_node_picked=$is_node_picked_by_menu
        [[ $change_info_status == 2 ]] && return 2
        [[ $change_info_status == 0 ]] || return "$change_info_status"
        is_old_net=$net
        [[ $is_tcp_http ]] && net=http
        [[ $host ]] && net=$is_protocol-$net-tls
        [[ $is_reality && $net_type =~ 'http' ]] && net=rh2

        [[ $3 == 'auto' ]] && is_auto=1 || is_auto=
        # if is_dont_show_info exist, cant show info.
        is_dont_show_info=
        while :; do
            # if not prefer args, show change list and then get change id.
            if [[ ! $is_change_id ]]; then
                local -a change_menu_ids=() change_menu_labels=()
                local change_candidate change_menu_order
                change_menu_order=(21 13 14 15 16 1 2 3 10 9 5 4 6 17 18 19 20 12 7 8 11 0)
                for change_candidate in "${change_menu_order[@]}"; do
                    for v in "${is_can_change[@]}"; do
                        [[ $v == "$change_candidate" ]] || continue
                        change_menu_ids+=("$v")
                        if [[ $v == 0 ]]; then
                            change_menu_labels+=("$(_red "${change_labels[$v]}")")
                        else
                            change_menu_labels+=("${change_labels[$v]}")
                        fi
                        break
                    done
                done
                menu_select parent is_change_str "\n请选择更改:\n" "${change_menu_labels[@]}"
                change_choice_status=$?
                if [[ $change_choice_status == 2 ]]; then
                    [[ $change_node_picked ]] || return 2
                    # 退回选择节点：清空上一个节点的状态后重新选择。
                    is_config_file=
                    is_config_name=
                    is_protocol=
                    is_auto_get_config=
                    is_reality=
                    is_anytls_domain=
                    continue 2
                fi
                [[ $change_choice_status == 0 ]] || return 1
                is_change_id=${change_menu_ids[REPLY - 1]}
            fi
            case $is_change_id in
            full)
                add "$net" "${@:3}"
                ;;
            0)
                # new protocol
                is_set_new_protocol=1
                add "${@:3}"
                change_sub_status=$?
                if [[ $change_sub_status == 2 ]]; then
                    is_set_new_protocol=
                    [[ $change_choice_from_menu ]] || return 2
                    is_change_id=
                    continue
                fi
                ;;
            1)
                # new port
                is_new_port=$3
                if [[ $4 ]]; then
                    is_new_servername=$4
                    is_servername=$4
                fi
                [[ $host && ! $is_caddy || $is_no_auto_tls ]] && { err "($is_config_file) 不支持更改端口, 因为没啥意义."; return 1; }
                if [[ $is_new_port && ! $is_auto ]]; then
                    [[ ! $(is_test port "$is_new_port") ]] && { err "请输入正确的端口, 可选(1-65535)"; return 1; }
                    [[ $is_new_port != 443 && $(node_port_used "$is_new_port" "$is_protocol") && ${is_protocol,,} != snell ]] && { err "无法使用 ($is_new_port) 端口"; return 1; }
                fi
                [[ $is_auto ]] && get_port && is_new_port=$tmp_port
            [[ ! $is_new_port ]] && ask string is_new_port "请输入新监听端口 (1-65535):"
                if [[ $is_caddy && $host ]]; then
                    config_port_used "$is_new_port" "" tcp && { err "无法使用 ($is_new_port) 端口"; return 1; }
                    net=$is_old_net
                    is_node_https_port=$is_new_port
                    local caddy_change_cfg=${is_config_file:-$is_config_name}
                    shared_config_lock || { err "${shared_config_error:-无法获取公共配置锁}"; return 1; }
                    load caddy.sh
                    if ! caddy_tx_begin; then
                        shared_config_unlock
                        err "无法备份 Caddy 配置."
                        return 1
                    fi
                    if ! meta_set "$caddy_change_cfg" caddy_https_port "$is_new_port"; then
                        caddy_tx_cleanup
                        shared_config_unlock
                        err "无法保存 Caddy 端口配置."
                        return 1
                    fi
                    if ! caddy_config "$net"; then
                        caddy_tx_restore
                        caddy_tx_cleanup
                        shared_config_unlock
                        err "无法更新 Caddy 站点配置."
                        return 1
                    fi
                    caddy_apply_restart "Caddy 端口配置已更新" || {
                        shared_config_unlock
                        return 1
                    }
                    shared_config_unlock
                    info
                else
                    add "$net" "$is_new_port"
                fi
                ;;
            2)
                # new host
                is_new_host=$3
                [[ ! $host ]] && { err "($is_config_file) 不支持更改域名."; return 1; }
            [[ ! $is_new_host ]] && ask string is_new_host "请输入新域名 (需解析到本机公网 IP):"
                old_host=$host # del old host
                add "$net" "$is_new_host"
                ;;
            3)
                # new path
                is_new_path=$3
                [[ ! $path ]] && { err "($is_config_file) 不支持更改路径."; return 1; }
                [[ $is_auto ]] && get_uuid && is_new_path=/$tmp_uuid
            [[ ! $is_new_path ]] && ask string is_new_path "请输入新路径 (以 / 开头):"
                add "$net" auto auto "$is_new_path"
                ;;
            4)
                # new password
                is_new_pass=$3
                if [[ $ss_password || $password ]]; then
                    [[ $is_auto ]] && {
                        get_uuid && is_new_pass=$tmp_uuid
                        if [[ $ss_password ]]; then
                            is_new_pass=$(get ss2022)
                        fi
                    }
                else
                    err "($is_config_file) 不支持更改密码."
                    return 1
                fi
            [[ ! $is_new_pass ]] && ask string is_new_pass "请输入新密码 (输入不显示):"
                password=$is_new_pass
                ss_password=$is_new_pass
                is_socks_pass=$is_new_pass
                add "$net"
                ;;
            5)
                # new uuid
                is_new_uuid=$3
                [[ ! $uuid ]] && { err "($is_config_file) 不支持更改 UUID."; return 1; }
                [[ $is_auto ]] && get_uuid && is_new_uuid=$tmp_uuid
            [[ ! $is_new_uuid ]] && ask string is_new_uuid "请输入新 UUID (输入不显示):"
                add "$net" auto "$is_new_uuid"
                ;;
            6)
                # new method
                is_new_method=$3
                is_new_ss_password=$ss_password
                [[ $net != 'ss' ]] && { err "($is_config_file) 不支持更改加密方式."; return 1; }
                [[ $is_auto ]] && is_new_method=$is_random_ss_method
                if [[ ! $is_new_method ]]; then
                    select_ss_method
                    ss_method_status=$?
                    if [[ $ss_method_status == 2 ]]; then
                        [[ $change_choice_from_menu ]] || return 2
                        is_change_id=
                        continue
                    fi
                    [[ $ss_method_status == 0 ]] || return 1
                    is_new_method=$ss_method
                fi
                if [[ $(grep 2022 <<<"$is_new_method") ]] && ! ss_password_valid_for_method "$is_new_method" "$is_new_ss_password"; then
                    is_new_ss_password=$(ss_password_for_method "$is_new_method")
                    msg "\n已根据新的加密方式自动更新密码: $(_green "$is_new_ss_password")\n"
                fi
                if [[ $is_new_ss_password ]]; then
                    add "$net" auto "$is_new_ss_password" "$is_new_method"
                else
                    add "$net" auto auto "$is_new_method"
                fi
                ;;
            7)
                # new remote addr
                is_new_door_addr=$3
                [[ $net != 'direct' ]] && { err "($is_config_file) 不支持更改目标地址."; return 1; }
            [[ ! $is_new_door_addr ]] && ask string is_new_door_addr "请输入新的目标地址 (IPv4、IPv6 或域名):"
                door_addr=$is_new_door_addr
                add "$net"
                ;;
            8)
                # new remote port
                is_new_door_port=$3
                [[ $net != 'direct' ]] && { err "($is_config_file) 不支持更改目标端口."; return 1; }
                [[ ! $is_new_door_port ]] && {
                ask string door_port "请输入新的目标端口 (1-65535):"
                    is_new_door_port=$door_port
                }
                add "$net" auto auto "$is_new_door_port"
                ;;
            9)
                # new is_private_key is_public_key
                is_new_private_key=$3
                is_new_public_key=$4
                [[ ! $is_reality ]] && { err "($is_config_file) 不支持更改密钥."; return 1; }
                if [[ $is_auto ]]; then
                    get_pbk
                    add "$net"
                else
                    [[ $is_new_private_key && ! $is_new_public_key ]] && {
                        err "无法找到 Public key."
                        return 1
                    }
                    [[ ! $is_new_private_key ]] && ask string is_new_private_key "请输入新的私钥 (输入不显示):"
                    [[ ! $is_new_public_key ]] && ask string is_new_public_key "请输入新的公钥:"
                    if [[ $is_new_private_key == "$is_new_public_key" ]]; then
                        err "Private key 和 Public key 不能一样."
                        return 1
                    fi
                    is_tmp_json=$is_conf_dir/$is_config_file-$uuid
                    cp -f "$is_conf_dir/$is_config_file" "$is_tmp_json"
                    sed -i "s#$is_private_key" "#$is_new_private_key#" "$is_tmp_json"
                    "$is_core_bin" check -c "$is_tmp_json" &>/dev/null
                    if [[ $? != 0 ]]; then
                        is_key_err=1
                        is_key_err_msg="Private key 无法通过测试."
                    fi
                    sed -i "s#$is_new_private_key" "#$is_new_public_key#" "$is_tmp_json"
                    "$is_core_bin" check -c "$is_tmp_json" &>/dev/null
                    if [[ $? != 0 ]]; then
                        is_key_err=1
                        is_key_err_msg+="Public key 无法通过测试."
                    fi
                    rm "$is_tmp_json"
                    [[ $is_key_err ]] && { err "$is_key_err_msg"; return 1; }
                    is_private_key=$is_new_private_key
                    is_public_key=$is_new_public_key
                    is_test_json=
                    add "$net"
                fi
                ;;
            10)
                # new serverName
                is_new_servername=$3
                [[ ! $is_reality ]] && { err "($is_config_file) 不支持更改 serverName."; return 1; }
                if [[ $is_auto ]]; then
                    is_new_servername=$(sni_select_auto)
                elif [[ ! $is_new_servername ]]; then
                    sni_interactive_pick
                    change_sub_status=$?
                    if [[ $change_sub_status == 2 ]]; then
                        [[ $change_choice_from_menu ]] || return 2
                        is_change_id=
                        continue
                    fi
                    [[ $change_sub_status == 0 ]] || return 1
                    is_new_servername=$sni_picked_domain
                fi
                is_servername=$is_new_servername
                add "$net"
                ;;
            11)
                # new proxy site
                is_new_proxy_site=$3
                [[ ! $is_caddy || ! $host ]] && {
                    err "($is_config_file) 不支持更改伪装网站."
                    return 1
                }
                [[ ! -f $is_caddy_conf/${host}.conf.add ]] && { err "无法配置伪装网站."; return 1; }
                [[ ! $is_new_proxy_site ]] && ask string is_new_proxy_site "请输入新的反向代理目标域名 (例如 example.com):"
                proxy_site=$(sed 's#^.*//##;s#/$##' <<<"$is_new_proxy_site")
                load caddy.sh
                shared_config_lock || { err "${shared_config_error:-无法获取公共配置锁}"; return 1; }
                if ! caddy_tx_begin; then
                    shared_config_unlock
                    err "无法备份 Caddy 配置."
                    return 1
                fi
                if ! caddy_config proxy; then
                    caddy_tx_restore
                    caddy_tx_cleanup
                    shared_config_unlock
                    err "无法更新伪装网站配置."
                    return 1
                fi
                caddy_apply_restart "伪装网站配置已更新" || {
                    shared_config_unlock
                    return 1
                }
                shared_config_unlock
                msg "\n已更新伪装网站为: $(_green "$proxy_site") \n"
                ;;
            12)
                # new socks user
                [[ ! $is_socks_user ]] && { err "($is_config_file) 不支持更改用户名 (Username)."; return 1; }
            ask string is_socks_user "请输入新用户名:"
                add "$net"
                ;;
            13)
                # update share link node name (does not rename json file)
                is_new_name=$3
            [[ ! $is_new_name ]] && ask string is_new_name "请输入新的节点名称 (不能为空):"
                is_new_name=${is_new_name%.json}
                [[ ! $is_new_name ]] && { err "节点名称不能为空."; return 1; }
                is_old_name=$(node_name_for_link "$is_config_file")
                [[ "$is_old_name" == "$is_new_name" ]] && { err "新节点名称与当前名称一致."; return 1; }
                meta_set "$is_config_file" node_name "$is_new_name"
                msg "\n已更新节点名称为: $(_green "$is_new_name")\n"
                info
                ;;
            14)
                edit_node_outbound_mode
                change_sub_status=$?
                if [[ $change_sub_status == 2 ]]; then
                    [[ $change_choice_from_menu ]] || return 2
                    is_change_id=
                    continue
                fi
                ;;
            15)
                is_new_entry_addr=$3
                is_entry_addr_reset=
                if [[ $is_new_entry_addr == auto ]]; then
                    is_new_entry_addr=
                    is_entry_addr_reset=1
                fi
                if [[ ! $is_new_entry_addr && ! $is_entry_addr_reset ]]; then
                    form_cancel_tip
                    echo -ne "请输入分享链接中的服务器地址 (IPv4、IPv6 或域名；输入 auto 恢复公网 IP，直接回车取消):"
                    form_read -r is_new_entry_addr || return 1
                    if [[ $is_new_entry_addr == auto ]]; then
                        is_new_entry_addr=
                        is_entry_addr_reset=1
                    fi
                fi
                if [[ ! $is_entry_addr_reset ]]; then
                    case $is_new_entry_addr in
                    '' | 0 | q | Q)
                        msg "\n已取消，分享地址保持不变。"
                        form_cancel
                        return 1
                        ;;
                    esac
                fi
                is_new_entry_addr=$(sync_entry_addr_config "$is_config_file" "$is_new_entry_addr") || { err "入口地址更新失败: $is_new_entry_addr"; return 1; }
                msg "\n已更新入口地址为: $(_green "$is_new_entry_addr")\n"
                info
                ;;
            17)
                # psk
                [[ $is_protocol == snell ]] || { err "($is_config_file) 不支持更改 Snell PSK."; return 1; }
                is_new_snell_psk=$3
                [[ $is_auto ]] && is_new_snell_psk=$(get_snell_psk)
            [[ ! $is_new_snell_psk ]] && ask string is_new_snell_psk "请输入新的 Snell PSK (输入不显示):"
                if [[ $snell_version == 6 ]]; then
                    ((${#is_new_snell_psk} >= 12 && ${#is_new_snell_psk} <= 255)) || { err "Snell v6 PSK 长度必须在 12 到 255 字符之间. $is_err_tips"; return 1; }
                fi
                snell_psk=$is_new_snell_psk
                add snell
                ;;
            18)
                # snell-version
                [[ $is_protocol == snell ]] || { err "($is_config_file) 不支持更改 Snell 版本."; return 1; }
                is_new_snell_version=$3
                [[ $is_auto ]] && is_new_snell_version=6
                [[ ! $is_new_snell_version ]] && {
            ask string is_new_snell_version "请输入 Snell 版本 (5 或 6):"
                }
                snell_version_valid "$is_new_snell_version" || { err "Snell 版本只支持 5 或 6. $is_err_tips"; return 1; }
                if [[ $is_new_snell_version == 6 && $snell_version != 6 ]]; then
                    # migrating v5 -> v6
                    unset snell_obfs_mode
                    snell_mode=default
                    if ((${#snell_psk} < 12)); then
                        warn "原 PSK 长度不足 12 位，已自动生成符合 v6 规范的新 PSK."
                        snell_psk=$(get_snell_psk)
                    fi
                elif [[ $is_new_snell_version == 5 && $snell_version != 5 ]]; then
                    # migrating v6 -> v5
                    unset snell_mode
                    snell_obfs_mode=none
                fi
                snell_version=$is_new_snell_version
                add snell
                ;;
            19)
                # obfs-mode
                [[ $is_protocol == snell ]] || { err "($is_config_file) 不支持更改 Snell 混淆模式."; return 1; }
                if [[ $snell_version == 6 ]]; then
                    # smart routing for v6 node
                    if [[ $3 =~ ^(default|unshaped|unsafe-raw)$ ]]; then
                        snell_mode=$3
                        add snell
                        return
                    fi
                    if [[ $3 == 'auto' || $3 == 'none' || $3 == 'http' ]]; then
                        warn "当前为 Snell v6 节点，不支持混淆模式 (obfs_mode)，已自动转换为默认运行模式 (mode: default)."
                        snell_mode=default
                        add snell
                        return
                    fi
                    # interactive prompt for mode
                    select_snell_mode "\n当前为 Snell v6 节点，请选择运行模式:\n$(snell_mode_desc)\n"
                    snell_status=$?
                    if [[ $snell_status == 2 ]]; then
                        [[ $change_choice_from_menu ]] || return 2
                        is_change_id=
                        continue
                    fi
                    [[ $snell_status == 0 ]] || return 1
                    snell_mode=$is_new_snell_mode
                    add snell
                    return
                fi
                is_new_snell_obfs_mode=$3
                [[ $is_new_snell_obfs_mode == auto ]] && is_new_snell_obfs_mode=none
                if [[ ! $is_new_snell_obfs_mode ]]; then
                    select_snell_obfs_mode "\n选择 Snell 混淆模式:\n"
                    snell_status=$?
                    if [[ $snell_status == 2 ]]; then
                        [[ $change_choice_from_menu ]] || return 2
                        is_change_id=
                        continue
                    fi
                    [[ $snell_status == 0 ]] || return 1
                fi
                snell_obfs_mode=$is_new_snell_obfs_mode
                add snell
                ;;
            20)
                # mode
                if [[ $is_protocol != snell ]]; then
                    # backward compatibility for non-snell outbound mode
                    edit_node_outbound_mode
                    return
                fi
                if [[ $snell_version == 5 ]]; then
                    # smart routing for v5 node
                    if [[ $3 =~ ^(none|http)$ ]]; then
                        snell_obfs_mode=$3
                        add snell
                        return
                    fi
                    if [[ $3 == 'auto' || $3 =~ ^(default|unshaped|unsafe-raw)$ ]]; then
                        warn "当前为 Snell v5 节点，不支持运行模式 (mode)，已自动转换为默认混淆模式 (obfs_mode: none)."
                        snell_obfs_mode=none
                        add snell
                        return
                    fi
                    select_snell_obfs_mode "\n当前为 Snell v5 节点，请选择混淆模式:\n"
                    snell_status=$?
                    if [[ $snell_status == 2 ]]; then
                        [[ $change_choice_from_menu ]] || return 2
                        is_change_id=
                        continue
                    fi
                    [[ $snell_status == 0 ]] || return 1
                    snell_obfs_mode=$is_new_snell_obfs_mode
                    add snell
                    return
                fi
                is_new_snell_mode=$3
                [[ $is_new_snell_mode == auto ]] && is_new_snell_mode=default
                if [[ ! $is_new_snell_mode ]]; then
                    select_snell_mode "\n请选择 Snell v6 运行模式:\n$(snell_mode_desc)\n"
                    snell_status=$?
                    if [[ $snell_status == 2 ]]; then
                        [[ $change_choice_from_menu ]] || return 2
                        is_change_id=
                        continue
                    fi
                    [[ $snell_status == 0 ]] || return 1
                fi
                snell_mode_valid "$is_new_snell_mode" || { err "Snell 运行模式只支持 default, unshaped 或 unsafe-raw. $is_err_tips"; return 1; }
                snell_mode=$is_new_snell_mode
                add snell
                ;;
            16)
                # view current share link
                url_qr url
                ;;
            21)
                # note
                note_apply_cli "$is_config_file" "${@:3}" || return $?
                info
                ;;
            esac
            break 2
        done
    done
    is_change_id=
}

# --- extracted from src/core.sh lines 1459-1509 ---
# delete config.
del() {
    # dont get ip
    is_dont_get_ip=1
    local deleted_config_file
    [[ $is_select_delete_node ]] && unset is_config_file is_conf_dir_empty
    [[ $is_conf_dir_empty ]] && return # not found any json file.
    # get a config file
    [[ ! $is_config_file ]] && { get info "$1" || return $?; }
    if [[ $is_config_file ]]; then
        if [[ $is_main_start && ! $is_no_del_msg ]]; then
            local delete_target=$is_config_file
            if [[ $is_config_name && $is_config_name != "$is_config_file" ]]; then
                delete_target="$is_config_name ($is_config_file)"
            fi
            if ! confirm_action "确认删除节点“$delete_target”（将重启 sing-box）"; then
                msg "已取消删除节点。"
                return 2
            fi
        fi
        deleted_config_file=$is_config_file
        apply_node_config_lifecycle delete "$deleted_config_file" || {
            err "$node_lifecycle_error"
            return 1
        }
        [[ ! $is_no_del_msg ]] && _green "\n已删除: $is_config_file\n"

        [[ $is_caddy ]] && {
            is_del_host=$host
            [[ $is_change ]] && {
                [[ ! $old_host ]] && return # no host exist or not set new host;
                is_del_host=$old_host
            }
            if [[ $is_del_host && $host != "$old_host" && -f $is_caddy_conf/$is_del_host.conf ]]; then
                load caddy.sh
                shared_config_lock || { err "${shared_config_error:-无法获取公共配置锁}"; return 1; }
                if ! caddy_tx_begin; then
                    shared_config_unlock
                    err "无法备份 Caddy 配置."
                    return 1
                fi
                if ! caddy_sync_host_site "$is_del_host"; then
                    caddy_tx_restore
                    caddy_tx_cleanup
                    shared_config_unlock
                    err "无法更新 Caddy 站点配置."
                    return 1
                fi
                if [[ ! $is_new_json ]]; then
                    caddy_apply_restart "已移除 Caddy 站点配置" || {
                        shared_config_unlock
                        return 1
                    }
                    is_del_host=
                else
                    caddy_tx_cleanup
                fi
                shared_config_unlock
            fi
        }
    fi
    if [[ ! $(ls "$is_conf_dir" | grep .json) && ! $is_change ]]; then
        warn "当前配置目录为空! 因为你刚刚删除了最后一个配置文件."
        is_conf_dir_empty=1
    fi
    unset is_dont_get_ip
    if [[ $is_dont_auto_exit ]]; then
        unset is_config_file
    fi
    return 0
}

# --- extracted from src/core.sh lines 1674-1695 ---
# 选择添加节点使用的协议，供添加流程与「返回选择协议」复用。
select_node_protocol() {
    local protocol_status protocol_index
    if [[ $is_no_auto_tls ]]; then
        is_tmp_list=()
        for v in "${protocol_list[@]}"; do
            [[ $(grep -i "\-tls$" <<<"$v") ]] && is_tmp_list+=("$v")
        done
        menu_select parent is_new_protocol "\n选择协议:\n" "${is_tmp_list[@]}"
    else
        is_tmp_list=()
        for protocol_index in "${!protocol_list[@]}"; do
            case $protocol_index in
            5 | 6 | 10 | 17) is_tmp_list+=('--') ;;
            esac
            is_tmp_list+=("${protocol_list[$protocol_index]}")
        done
        menu_select parent is_new_protocol "\n选择协议:\n" "${is_tmp_list[@]}"
    fi
    protocol_status=$?
    return "$protocol_status"
}

# --- extracted from src/core.sh lines 1697-2135 ---
# add a config
add() {
    local caddy_shared_lock= protocol_choice_status ss_method_status sni_pick_status= is_protocol_from_menu=
    is_install_caddy=
    if [[ ! $is_change ]]; then
        is_node_https_port=
        old_host=
    fi
    is_custom_node_name=
    is_custom_node_note=
    [[ ! $1 && ! $is_change ]] && unset is_new_protocol
    if [[ ! $is_change ]]; then
        is_servername=
        is_use_servername=
        json_str=
    fi
    is_lower=${1,,}
    if [[ $is_lower ]]; then
        case $is_lower in
        ws | tcp | quic | http)
            is_new_protocol=VMess-${is_lower^^}
            ;;
        wss | h2 | hu | vws | vh2 | vhu | tws | th2 | thu)
            is_new_protocol=$(sed -E "s/^V/VLESS-/;s/^T/Trojan-/;/^(W|H)/{s/^/VMess-/};s/WSS/WS/;s/HU/HTTPUpgrade/;s/H2/HTTP2/" <<<"${is_lower^^}")-TLS
            ;;
        r | reality)
            is_new_protocol=VLESS-REALITY
            ;;
        rh2)
            is_new_protocol=VLESS-HTTP2-REALITY
            ;;
        ss)
            is_new_protocol=Shadowsocks
            ;;
        door | direct)
            is_new_protocol=Direct
            ;;
        tuic)
            is_new_protocol=TUIC
            ;;
        hy | hy2 | hysteria*)
            is_new_protocol=Hysteria2
            ;;
        trojan)
            is_new_protocol=Trojan
            ;;
        anytls)
            is_new_protocol=AnyTLS
            ;;
        socks*)
            is_new_protocol=SOCKS5
            ;;
        snell)
            is_new_protocol=Snell
            ;;
        *)
            case $is_lower in
            vless-h2-tls) is_new_protocol=VLESS-HTTP2-TLS ;;
            vmess-h2-tls) is_new_protocol=VMess-HTTP2-TLS ;;
            trojan-h2-tls) is_new_protocol=Trojan-HTTP2-TLS ;;
            esac
            if [[ ! $is_new_protocol ]]; then
                for v in "${protocol_list[@]}"; do
                    [[ $(grep -E -i "^$is_lower$" <<<"$v") ]] && is_new_protocol=$v && break
                done
            fi

            [[ ! $is_new_protocol ]] && { err "无法识别 ($1), 请使用: $is_core add [protocol] [args... | auto]"; return 1; }
            ;;
        esac
    fi

    # no prefer protocol
    if [[ ! $is_new_protocol ]]; then
        select_node_protocol
        protocol_choice_status=$?
        if [[ $protocol_choice_status == 2 ]]; then
            unset is_new_protocol
            [[ $is_change ]] || msg "\n已取消添加节点，返回节点管理菜单。\n"
            return 2
        fi
        [[ $protocol_choice_status == 0 ]] || return 1
        is_protocol_from_menu=1
    fi

    case ${is_new_protocol,,} in
    *-tls)
        is_use_tls=1
        is_use_host=$2
        is_use_uuid=$3
        is_use_path=$4
        is_add_opts="[host] [uuid] [/path]"
        ;;
    vmess* | tuic*)
        is_use_port=$2
        is_use_uuid=$3
        is_add_opts="[port] [uuid]"
        ;;
    trojan* | hysteria*)
        is_use_port=$2
        is_use_pass=$3
        is_add_opts="[port] [password]"
        ;;
    *reality*)
        is_reality=1
        is_use_port=$2
        is_use_uuid=$3
        is_use_servername=$4
        is_add_opts="[port] [uuid] [sni]"
        ;;
    shadowsocks)
        is_use_port=$2
        is_use_pass=$3
        is_use_method=$4
        is_add_opts="[port] [password] [method]"
        ;;
    direct)
        is_use_port=$2
        is_use_door_addr=$3
        is_use_door_port=$4
        is_add_opts="[port] [remote_addr] [remote_port]"
        ;;
    anytls*)
        is_use_port=$2
        is_use_pass=$3
        [[ $4 ]] && is_anytls_domain=$4
        is_add_opts="[port] [password] [domain]"
        ;;
    socks*)
        is_socks=1
        is_use_port=$2
        is_use_socks_user=$3
        is_use_socks_pass=$4
        is_add_opts="[port] [username] [password]"
        ;;
    snell)
        is_use_port=$2
        is_use_pass=$3
        is_use_version=$4
        is_add_opts="[port] [psk] [version]"
        ;;
    esac

    if [[ $is_change && $is_new_servername ]]; then
        is_use_servername=$is_new_servername
    fi

    [[ $1 && ! $is_change ]] && {
        msg "\n使用协议: $is_new_protocol"
        # err msg tips
        is_err_tips="\n\n请使用: $(_green "$is_core add $1 $is_add_opts") 来添加 $is_new_protocol 配置"
    }

    # remove old protocol args
    if [[ $is_set_new_protocol ]]; then
        case $is_old_net in
        h2 | ws | httpupgrade)
            old_host=$host
            [[ ! $is_use_tls ]] && unset host is_no_auto_tls
            ;;
        reality)
            net_type=
            [[ ! $(grep -i reality <<<"$is_new_protocol") ]] && is_reality=
            ;;
        ss)
            [[ $(is_test uuid "$ss_password") ]] && uuid=$ss_password
            ;;
        esac
        [[ ! $(is_test uuid "$uuid") ]] && uuid=
        [[ $(is_test uuid "$password") ]] && uuid=$password
    fi

    # no-auto-tls only use h2,ws,grpc
    if [[ $is_no_auto_tls && ! $is_use_tls ]]; then
        err "$is_new_protocol 不支持手动配置 tls."
        return 1
    fi

    # prefer args.
    if [[ $2 ]]; then
        for v in is_use_port is_use_uuid is_use_host is_use_path is_use_pass is_use_method is_use_door_addr is_use_door_port is_use_version; do
            [[ ${!v} == 'auto' ]] && unset "$v"
        done

        if [[ $is_use_port ]]; then
            [[ ! $(is_test port "${is_use_port}") ]] && {
                err "($is_use_port) 不是一个有效的端口. $is_err_tips"
                return 1
            }
            if [[ $(node_port_used "$is_use_port" "$is_new_protocol") && ! $is_gen && ${is_new_protocol,,} != snell ]]; then
                err "无法使用 ($is_use_port) 端口. $is_err_tips"
                return 1
            fi
            port=$is_use_port
        fi
        if [[ $is_use_door_port ]]; then
            [[ ! $(is_test port "${is_use_door_port}") ]] && {
                err "(${is_use_door_port}) 不是一个有效的目标端口. $is_err_tips"
                return 1
            }
            door_port=$is_use_door_port
        fi
        if [[ $is_use_uuid ]]; then
            [[ ! $(is_test uuid "$is_use_uuid") ]] && {
                err "($is_use_uuid) 不是一个有效的 UUID. $is_err_tips"
                return 1
            }
            uuid=$is_use_uuid
        fi
        if [[ $is_use_path ]]; then
            [[ ! $(is_test path "$is_use_path") ]] && {
                err "($is_use_path) 不是有效的路径. $is_err_tips"
                return 1
            }
            path=$is_use_path
        fi
        if [[ $is_use_method ]]; then
            is_tmp_use_name=加密方式
            is_tmp_list=("${ss_method_list[@]}")
            for v in "${is_tmp_list[@]}"; do
                [[ $(grep -E -i "^${is_use_method}$" <<<"$v") ]] && is_tmp_use_type=$v && break
            done
            [[ ! ${is_tmp_use_type} ]] && {
                warn "(${is_use_method}) 不是一个可用的${is_tmp_use_name}."
                msg "${is_tmp_use_name}可用如下: "
                for v in "${is_tmp_list[@]}"; do
                    msg "\t\t$v"
                done
                msg "$is_err_tips\n"
                exit 1
            }
            ss_method=$is_tmp_use_type
        fi
        if [[ $is_use_pass ]]; then
            if [[ ${is_new_protocol,,} == snell ]]; then
                snell_psk=$is_use_pass
            else
                ss_password=$is_use_pass
                password=$is_use_pass
            fi
        fi
        [[ $is_use_version ]] && snell_version=$is_use_version
        [[ $is_use_host ]] && host=$is_use_host
        [[ $is_use_door_addr ]] && door_addr=$is_use_door_addr
        [[ $is_use_servername ]] && is_servername=$is_use_servername
        [[ $is_use_socks_user ]] && is_socks_user=$is_use_socks_user
        [[ $is_use_socks_pass ]] && is_socks_pass=$is_use_socks_pass
    fi

    # anytls with domain (ACME TLS)
    if [[ $is_anytls_domain && ! $is_change && ! $is_gen ]]; then
        get_ip
        host=$is_anytls_domain
        get host-test
        host=
    fi

    if [[ $is_use_tls ]]; then
        if [[ ! $is_no_auto_tls && ! $is_caddy && ! $is_gen && ! $is_dont_test_host ]]; then
            # test auto tls
            [[ $(is_test port_used 80) || $(is_test port_used 443) ]] && {
                get_port
                is_http_port=$tmp_port
                get_port
                is_https_port=$tmp_port
                warn "端口 (80 或 443) 已经被占用, 你也可以考虑使用 no-auto-tls"
                msg "\e[41m no-auto-tls 帮助(help)\e[0m: $(msg_ul https://github.com/ouones/one-singbox/blob/main/docs/usage.md)\n"
                msg "\n Caddy 将使用非标准端口实现自动配置 TLS, HTTP:$is_http_port HTTPS:$is_https_port\n"
                if ! confirm_action "确认使用非标准端口安装 Caddy"; then
                    msg "\n已取消安装 Caddy，本次添加节点已取消。"
                    form_cancel
                    return 1
                fi
            }
            is_install_caddy=1
        fi
        # set host
        [[ ! $host ]] && ask string host "输入域名 (需解析到本机公网 IP):"
        if [[ $host && ! $(is_test domain "$host") ]]; then
            err "域名 ($host) 格式无效."
            return 1
        fi
        # test host dns
        get host-test
    else
        # for main menu start, dont auto create args
        if [[ $is_main_start ]]; then

            # set port
            [[ ! $port ]] && {
                get_port
                is_default_arg=$tmp_port
                ask string port "输入监听端口 (1-65535，回车自动分配 $is_default_arg):"
            }

            case ${is_new_protocol,,} in
            socks*)
                # set user
                [[ ! $is_socks_user ]] && ask string is_socks_user "输入用户名:"
                # set password
                [[ ! $is_socks_pass ]] && {
                    [[ ! $tmp_uuid ]] && get_uuid
                    is_default_arg=$tmp_uuid
                    ask string is_socks_pass "输入密码 (回车自动生成；输入不显示):"
                }
                ;;
            shadowsocks)
                # set method
                if [[ ! $ss_method ]]; then
                    while :; do
                        select_ss_method
                        ss_method_status=$?
                        [[ $ss_method_status == 2 ]] || break
                        if [[ ! $is_protocol_from_menu ]]; then
                            msg "\n已取消添加节点，返回节点管理菜单。\n"
                            return 2
                        fi
                        # 按 0 退回「选择协议」，按重新选定的协议继续添加。
                        select_node_protocol
                        protocol_choice_status=$?
                        if [[ $protocol_choice_status == 2 ]]; then
                            unset is_new_protocol
                            [[ $is_change ]] || msg "\n已取消添加节点，返回节点管理菜单。\n"
                            return 2
                        fi
                        [[ $protocol_choice_status == 0 ]] || return 1
                        [[ ${is_new_protocol,,} == shadowsocks ]] || {
                            add "$is_new_protocol"
                            return $?
                        }
                    done
                    [[ $ss_method_status == 0 ]] || return 1
                fi
                # set password
                [[ ! $ss_password ]] && {
                    if [[ $(grep 2022 <<<"$ss_method") ]]; then
                        is_default_arg=$(get ss2022)
                    else
                        [[ ! $tmp_uuid ]] && get_uuid
                        is_default_arg=$tmp_uuid
                    fi
                    ask string ss_password "输入密码 (回车自动生成；输入不显示):"
                }
                ;;
            esac

        fi
    fi

    if [[ ${is_new_protocol,,} == snell ]]; then
        [[ ! $port ]] && get_port && port=$tmp_port
        [[ ! $snell_psk ]] && snell_psk=$(get_snell_psk)
        [[ ! $snell_version ]] && snell_version=6
        if [[ $snell_version == 6 ]]; then
            [[ ! $snell_mode ]] && snell_mode=default
            unset snell_obfs_mode
        else
            [[ ! $snell_obfs_mode ]] && snell_obfs_mode=none
            unset snell_mode
        fi
        validate_snell || return $?
    fi

    # Dokodemo-Door
    if [[ $is_new_protocol == 'Direct' ]]; then
        # set remote addr
        [[ ! $door_addr ]] && ask string door_addr "输入目标地址 (IPv4、IPv6 或域名):"
        # set remote port
        [[ ! $door_port ]] && ask string door_port "输入目标端口 (1-65535):"
    fi

    # Shadowsocks 2022
    if [[ $(grep 2022 <<<"$ss_method") ]]; then
        # test ss2022 password
        [[ $ss_password ]] && {
            is_test_json=1
            create server Shadowsocks
            [[ ! $tmp_uuid ]] && get_uuid
            is_test_json_save=$is_conf_dir/tmp-test-$tmp_uuid
            cat <<<"$is_new_json" >"$is_test_json_save"
            "$is_core_bin" check -c "$is_test_json_save" &>/dev/null
            if [[ $? != 0 ]]; then
                warn "当前 Shadowsocks 加密方式 ($ss_method) 不支持此密码。脚本将自动生成可用密码。"
                ss_password=
                # create new json.
                json_str=
            fi
            is_test_json=
            rm -f "$is_test_json_save"
        }

    fi

    # install caddy
    if [[ $is_install_caddy ]]; then
        install_caddy
    fi

    if [[ $is_caddy && $host && ! $is_no_auto_tls && ! $is_gen ]]; then
        shared_config_lock || { err "${shared_config_error:-无法获取公共配置锁}"; return 1; }
        caddy_shared_lock=1
    fi

    if [[ $is_main_start && ! $is_change && ! $is_gen ]]; then
        form_cancel_tip literal_zero
        echo -ne "输入节点名称 (回车自动生成 8 位名称):"
        form_read -r is_custom_node_name || return 1
        case $is_custom_node_name in
        q | Q)
            msg "\n已取消添加节点。"
            form_cancel
            return 1
            ;;
        esac
        is_custom_node_name=$(sed 's/^[[:space:]]*//;s/[[:space:]]*$//' <<<"$is_custom_node_name")
        is_custom_node_name=${is_custom_node_name%.json}
        [[ ! $is_custom_node_name ]] && is_custom_node_name=$(random_node_name)
        echo -ne "输入备注 (可选，直接回车跳过):"
        if note_read_line is_custom_node_note; then
            is_custom_node_note=$(note_trim "$is_custom_node_note")
        else
            is_custom_node_note=
        fi
    fi

    if [[ $is_main_start && ! $is_change && ! $is_gen && ${is_new_protocol,,} == *reality* && ! $is_servername ]]; then
        sni_interactive_pick
        sni_pick_status=$?
        if [[ $sni_pick_status == 2 ]]; then
            msg "\n已取消添加节点。"
            return 2
        fi
        [[ $sni_pick_status == 0 ]] || return 1
        is_servername=$sni_picked_domain
    fi

    # create json
    local add_rc=0
    create server "$is_new_protocol" || {
        add_rc=$?
        [[ $caddy_shared_lock ]] && shared_config_unlock
        return "$add_rc"
    }
    # show config info.
    info
    [[ $caddy_shared_lock ]] && shared_config_unlock
    return 0
}

# --- extracted from src/core.sh lines 2137-2425 ---
# get config info
# or somes required args
get() {
    local get_status is_cfg_item is_file_display_list
    case $1 in
    addr)
        is_public_port=$port
        is_addr=$host
        [[ ! $is_addr && $is_config_file ]] && is_addr=$(meta_get "$is_config_file" '.entry_addr')
        [[ ! $is_addr && $is_listen_addr && $is_listen_addr != "::" && $is_listen_addr != "0.0.0.0" ]] && is_addr=$is_listen_addr
        [[ ! $is_addr ]] && {
            get_ip
            is_addr=$ip
            [[ $(grep ":" <<<"$ip") ]] && is_addr="[$ip]"
        }
        # IPv6 地址加方括号 (URL 格式要求)
        if [[ $is_addr == *:* && $is_addr != \[*\] ]]; then
            is_addr="[$is_addr]"
        fi
        return 0
        ;;
    new)
        [[ ! $host ]] && get_ip
        [[ ! $port ]] && get_port && port=$tmp_port
        if [[ ! $uuid ]]; then
            get_uuid && uuid=$tmp_uuid
        fi
        return 0
        ;;
    file)
        is_file_str=$2
        [[ ! $is_file_str ]] && is_file_str='.json$'
        is_all_json=()
        shopt -s nullglob
        for is_json_file in "$is_conf_dir"/*.json; do
            is_json_name=${is_json_file##*/}
            [[ $is_json_name == relay-* || $is_json_name =~ dynamic-port-.*-link ]] && continue
            grep -E -i -q -- "$is_file_str" <<<"$is_json_name" || continue
            is_all_json+=("$is_json_name")
            [[ ${#is_all_json[@]} -ge 233 ]] && break
        done
        shopt -u nullglob
        [[ ! $is_all_json ]] && { err "无法找到相关的配置文件: $2"; return 1; }
        [[ ${#is_all_json[@]} -eq 1 && ! $is_select_delete_node ]] && is_config_file=$is_all_json && is_auto_get_config=1
        [[ ! $is_config_file ]] && {
            [[ $is_dont_auto_exit ]] && return 0
            is_file_display_list=()
            for is_cfg_item in "${is_all_json[@]}"; do
                is_file_display_list+=("$(node_list_label "$is_cfg_item")")
            done
            menu_select parent is_config_file "\n选择节点:\n" "${is_file_display_list[@]}"
            get_status=$?
            [[ $get_status == 2 ]] && return 2
            [[ $get_status == 0 ]] || return 1
            is_config_file=${is_all_json[REPLY - 1]}
            export is_config_file
            # 标记节点来自选择列表，便于上层修改流程把 0 退回本页。
            is_node_picked_by_menu=1
        }
        return 0
        ;;
    info)
        is_tcp_http=
        get file "$2"
        get_status=$?
        [[ $get_status == 2 ]] && return 2
        [[ $get_status == 0 ]] || return "$get_status"
        if [[ $is_config_file ]]; then
            is_json_str=$(json_strip_comments "$is_conf_dir/$is_config_file")
            is_json_data=$(jq -r '(.inbounds[0]|.type,.listen_port,.listen,(.users[0]|.uuid,.password,.username),.method,.password,.override_port,.override_address,(.transport|.type,.path,.headers.host),(.tls|.server_name,.reality.private_key)),(.outbounds[1].tag,.inbounds[0].version,.inbounds[0].psk,.inbounds[0].obfs_mode,.inbounds[0].mode)' <<<"$is_json_str")
            [[ $? != 0 ]] && { err "无法读取此文件: $is_config_file"; return 1; }
            is_up_var_set=(null is_protocol port is_listen_addr uuid password username ss_method ss_password door_port door_addr net_type path host is_servername is_private_key is_public_key snell_version snell_psk snell_obfs_mode snell_mode)
            [[ $is_debug ]] && msg "\n------------- debug: $is_config_file -------------"
            mapfile -t is_json_data_list <<<"$is_json_data"
            i=0
            for v in "${is_json_data_list[@]}"; do
                ((i++))
                [[ ! $v ]] && v=null
                [[ $is_debug ]] && msg "$i-${is_up_var_set[$i]}: $v"
                printf -v "${is_up_var_set[$i]}" '%s' "$v"
                export "${is_up_var_set[$i]}"
            done
            for v in "${is_up_var_set[@]}"; do
                [[ ${!v} == 'null' ]] && unset "$v"
            done

            if [[ $is_private_key ]]; then
                is_reality=1
                net_type+=reality
                is_public_key=${is_public_key/public_key_/}
            fi
            is_socks_user=$username
            is_socks_pass=$password

            # extract anytls ACME domain
            [[ $is_protocol == 'anytls' ]] && {
                is_anytls_domain=$(jq -r '(.inbounds[0].tls.certificate_provider.domain[0] // .inbounds[0].tls.acme.domain[0]) // empty' <<<"$is_json_str" 2>/dev/null)
            }

            is_config_name=$is_config_file

            is_node_https_port=
            is_tmp_https_port=
            if [[ $is_caddy && $host ]]; then
                is_node_https_port=$(meta_get "$is_config_file" '.caddy_https_port')
                [[ $is_node_https_port =~ ^[1-9][0-9]*$ ]] || is_node_https_port=
                if [[ ! $is_node_https_port && -f $is_caddy_conf/$host.conf ]]; then
                    is_tmp_https_port=$(grep -E -o "^$host:[1-9][0-9]+" "$is_caddy_conf/$host.conf" | sed 's/.*://' | sort -u)
                    if [[ $is_tmp_https_port && $is_tmp_https_port != *$'\n'* ]]; then
                        is_node_https_port=$is_tmp_https_port
                    fi
                fi
            fi
            if [[ $host && ! -f $is_caddy_conf/$host.conf ]]; then
                is_no_auto_tls=1
            fi
            [[ $is_client && $host ]] && port=${is_node_https_port:-$is_https_port}
            get protocol "$is_protocol-$net_type" || return $?
        fi
        return 0
        ;;
    protocol)
        get addr # get host or server ip
        is_lower=${2,,}
        net=
        is_users="users:[{uuid:\"$uuid\"}]"
        is_tls_json='tls:{enabled:true,alpn:["h3"],key_path:"'$is_tls_key'",certificate_path:"'$is_tls_cer'"}'
        case $is_lower in
        vmess*)
            is_protocol=vmess
            [[ $is_lower =~ "tcp" || ! $net_type && $is_up_var_set ]] && net=tcp && json_str=$is_users
            ;;
        vless*)
            is_protocol=vless
            ;;
        tuic*)
            net=tuic
            is_protocol=$net
            [[ ! $password ]] && password=$uuid
            is_users="users:[{uuid:\"$uuid\",password:\"$password\"}]"
            json_str="$is_users,congestion_control:\"bbr\",$is_tls_json"
            ;;
        trojan*)
            is_protocol=trojan
            [[ ! $password ]] && password=$uuid
            is_users="users:[{password:\"$password\"}]"
            [[ ! $host ]] && {
                net=trojan
                json_str="$is_users,${is_tls_json/alpn\:\[\"h3\"\],/}"
            }
            ;;
        hysteria2*)
            net=hysteria2
            is_protocol=$net
            [[ ! $password ]] && password=$uuid
            json_str="users:[{password:\"$password\"}],$is_tls_json"
            ;;
        shadowsocks*)
            net=ss
            is_protocol=shadowsocks
            [[ ! $ss_method ]] && ss_method=$is_random_ss_method
            [[ ! $ss_password ]] && {
                ss_password=$uuid
                if [[ $(grep 2022 <<<"$ss_method") ]]; then
                    ss_password=$(get ss2022)
                fi
            }
            json_str="method:\"$ss_method\",password:\"$ss_password\""
            ;;
        direct*)
            net=direct
            is_protocol=$net
            json_str="override_port:$door_port,override_address:\"$door_addr\""
            ;;
        anytls*)
            net=anytls
            is_protocol=$net
            [[ ! $password ]] && password=$uuid
            is_users="users:[{password:\"$password\"}]"
            if [[ $is_anytls_domain ]]; then
                is_anytls_tls="tls:{enabled:true,certificate_provider:{type:\"acme\",domain:[\"$is_anytls_domain\"]}}"
            else
                is_anytls_tls="${is_tls_json/alpn\:\[\"h3\"\],/}"
            fi
            json_str="$is_users,$is_anytls_tls"
            ;;
        socks*)
            net=socks
            is_protocol=$net
            [[ ! $is_socks_user ]] && is_socks_user=sbuser
            [[ ! $is_socks_pass ]] && is_socks_pass=$uuid
            json_str="users:[{username: \"$is_socks_user\", password: \"$is_socks_pass\"}]"
            ;;
        snell*)
            net=snell
            is_protocol=snell
            [[ $snell_version ]] || snell_version=6
            if [[ $snell_version == 6 ]]; then
                [[ $snell_mode ]] || snell_mode=default
                unset snell_obfs_mode
            else
                [[ $snell_obfs_mode ]] || snell_obfs_mode=none
                unset snell_mode
            fi
            ;;
        *)
            err "无法识别协议: $is_config_file"
            return 1
            ;;
        esac
        [[ $net ]] && return # if net exist, dont need more json args
        [[ $host && $is_lower =~ "tls" ]] && {
            [[ ! $path ]] && path="/$uuid"
            is_path_host_json=",path:\"$path\",headers:{host:\"$host\"}"
        }
        case $is_lower in
        *quic*)
            net=quic
            is_json_add="$is_tls_json,transport:{type:\"$net\"}"
            ;;
        *ws*)
            net=ws
            is_json_add="transport:{type:\"$net\"$is_path_host_json,early_data_header_name:\"Sec-WebSocket-Protocol\"}"
            ;;
        *reality*)
            net=reality
            [[ ! $is_private_key ]] && get_pbk
            is_json_add="tls:{enabled:true,server_name:\"$is_servername\",reality:{enabled:true,handshake:{server:\"$is_servername\",server_port:443},private_key:\"$is_private_key\",short_id:[\"\"]}}"
            [[ $is_lower =~ "http" ]] && {
                is_json_add="$is_json_add,transport:{type:\"http\"}"
            } || {
                is_users=${is_users/uuid/flow:\"xtls-rprx-vision\",uuid}
            }
            ;;
        *http* | *h2*)
            net=http
            [[ $is_lower =~ "up" ]] && net=httpupgrade
            is_json_add="transport:{type:\"$net\"$is_path_host_json}"
            [[ $is_lower =~ "h2" || ! $is_lower =~ "httpupgrade" && $host ]] && {
                net=h2
                is_json_add="${is_tls_json/alpn\:\[\"h3\"\],/},$is_json_add"
            }
            ;;
        *)
            err "无法识别传输协议: $is_config_file"
            return 1
            ;;
        esac
        json_str="$is_users,$is_json_add"
        ;;
    host-test) # test host dns record; for auto *tls required.
        [[ $is_no_auto_tls || $is_gen || $is_dont_test_host ]] && return
        get_ip
        get ping
        if [[ ! $(grep "$ip" <<<"$is_host_dns") ]]; then
            msg "\n请将 ($(_red_bg "$host")) 解析到 ($(_red_bg "$ip"))"
            msg "\n如果使用 Cloudflare, 在 DNS 那; 关闭 (Proxy status / 代理状态), 即是 (DNS only / 仅限 DNS)"
            ask string y "确认域名已解析到本机公网 IP；如使用 Cloudflare，代理状态为“仅 DNS”。输入 y 继续:"
            get ping
            if [[ ! $(grep "$ip" <<<"$is_host_dns") ]]; then
                _cyan "\n测试结果: $is_host_dns"
                err "域名 ($host) 没有解析到 ($ip)"
                return 1
            fi
        fi
        ;;
    ssss | ss2022)
        ss_password_for_method "$ss_method"
        ;;
    ping)
        # is_ip_type="-4"
        # [[ $(grep ":" <<<$ip) ]] && is_ip_type="-6"
        # is_host_dns=$(ping $host $is_ip_type -c 1 -W 2 | head -1)
        is_dns_type="a"
        [[ $(grep ":" <<<"$ip") ]] && is_dns_type="aaaa"
        is_host_dns=$(_wget -qO- --header="accept: application/dns-json" "https://one.one.one.one/dns-query?name=$host&type=$is_dns_type")
        ;;
    reinstall)
        reinstall_script
        ;;
    esac
}

# --- extracted from src/core.sh lines 2427-2640 ---
# show info
info() {
    local info_target=${1:-${is_config_file:-$is_config_name}}
    local info_status i is_node_name is_vmess_url= is_quic_add= is_sha256= is_flow= is_net_type= is_insecure= is_type=
    local -a is_info_show=() is_info_str=()
    is_surge_str=
    is_url=
    [[ $is_gen ]] && return
    if [[ $info_target ]]; then
        get info "$info_target"
        info_status=$?
        [[ $info_status == 2 ]] && return 2
        [[ $info_status == 0 ]] || return "$info_status"
    elif [[ ! $is_protocol ]]; then
        get info "$1"
        info_status=$?
        [[ $info_status == 2 ]] && return 2
        [[ $info_status == 0 ]] || return "$info_status"
    fi
    # is_color=$(shuf -i 41-45 -n1)
    is_color=44
    local info_https_port=${is_node_https_port:-$is_https_port}
    is_node_name=$(node_name_for_link "${is_config_file:-$is_config_name}")
    case $net in
    ws | tcp | h2 | quic | http*)
        if [[ $host ]]; then
            is_color=45
            is_can_change=(0 1 2 3 5 13 14 15 16)
            is_info_show=(0 1 2 3 4 6 7 8)
            [[ $is_protocol == 'vmess' ]] && {
                is_vmess_url=$(jq -cn --arg ps "$is_node_name" --arg add "$is_addr" --arg port "$info_https_port" --arg id "$uuid" --arg net "$net" --arg host "$host" --arg path "$path" '{v:2,ps:$ps,add:$add,port:$port,id:$id,aid:"0",net:$net,host:$host,path:$path,tls:"tls"}')
                is_url=vmess://$(echo -n "$is_vmess_url" | base64 -w 0)
            } || {
                [[ $is_protocol == "trojan" ]] && {
                    uuid=$password
                    # is_info_str=($is_protocol $is_addr $is_https_port $password $net $host $path 'tls')
                    is_can_change=(0 1 2 3 4 13 14 15 16)
                    is_info_show=(0 1 2 10 4 6 7 8)
                }
                is_url="$is_protocol://$uuid@$host:$info_https_port?encryption=none&security=tls&type=$net&host=$host&path=$path#$is_node_name"
            }
            [[ $is_caddy ]] && is_can_change+=(11)
            is_info_str=("$is_protocol" "$is_addr" "$info_https_port" "$uuid" "$net" "$host" "$path" 'tls')
        else
            is_type=none
            is_can_change=(0 1 5 13 14 15 16)
            is_info_show=(0 1 2 3 4)
            is_info_str=("$is_protocol" "$is_addr" "$port" "$uuid" "$net")
            [[ $net == "http" ]] && {
                net=tcp
                is_type=http
                is_tcp_http=1
                is_info_show+=(5)
                is_info_str=("$is_protocol" "$is_addr" "$port" "$uuid" "tcp" "http")
            }
            [[ $net == "quic" ]] && {
                is_insecure=1
                is_info_show+=(8 9 20)
                is_info_str+=(tls h3 true)
                is_quic_add=",tls:\"tls\",alpn:\"h3\"" # cant add allowInsecure
            }
            is_vmess_url=$(jq -c "{v:2,ps:\"$is_node_name\",add:\"$is_addr\",port:\"$port\",id:\"$uuid\",aid:\"0\",net:\"$net\",type:\"$is_type\"$is_quic_add}" <<<{})
            is_url=vmess://$(echo -n "$is_vmess_url" | base64 -w 0)
        fi
        ;;
    ss)
        is_can_change=(0 1 4 6 13 14 15 16)
        is_info_show=(0 1 2 10 11)
        is_url="ss://$(echo -n "${ss_method}:${ss_password}" | base64 -w 0)@${is_addr}:${port}#$is_node_name"
        is_info_str=("$is_protocol" "$is_addr" "$port" "$ss_password" "$ss_method")
        ;;
    trojan)
        is_insecure=1
        is_can_change=(0 1 4 13 14 15 16)
        is_info_show=(0 1 2 10 4 8 20)
        is_url="$is_protocol://$password@$is_addr:$port?type=tcp&security=tls&insecure=1&allowInsecure=1#$is_node_name"
        is_info_str=("$is_protocol" "$is_addr" "$port" "$password" tcp tls true)
        ;;
    hy*)
        is_can_change=(0 1 4 13 14 15)
        is_info_show=(0 1 2 10 8 9 20)
        # fix xray core for client use.
        is_sha256=$(openssl x509 -noout -fingerprint -sha256 -in "$is_core_dir/bin/tls.cer" | sed 's/.*=//;s/://g')
        is_url="$is_protocol://$password@$is_addr:$port?alpn=h3&insecure=1&allowInsecure=1&pinSHA256=$is_sha256#$is_node_name"
        is_info_str=("$is_protocol" "$is_addr" "$port" "$password" tls h3 "true (设置, 固定证书>证书指纹(SHA-256): $is_sha256)")
        ;;
    tuic)
        is_insecure=1
        is_can_change=(0 1 4 5 13 14 15 16)
        is_info_show=(0 1 2 3 10 8 9 20 21)
        is_url="$is_protocol://$uuid:$password@$is_addr:$port?alpn=h3&insecure=1&allowInsecure=1&congestion_control=bbr#$is_node_name"
        is_info_str=("$is_protocol" "$is_addr" "$port" "$uuid" "$password" tls h3 true bbr)
        ;;
    reality)
        is_color=41
        is_can_change=(0 1 5 9 10 13 14 15 16)
        is_info_show=(0 1 2 3 15 4 8 16 17 18)
        is_flow=xtls-rprx-vision
        is_net_type=tcp
        [[ $net_type =~ "http" || ${is_new_protocol,,} =~ "http" ]] && {
            is_flow=
            is_net_type=h2
            is_info_show=(0 1 2 3 4 8 16 17 18)
        }
        is_info_str=("$is_protocol" "$is_addr" "${is_public_port:-$port}" "$uuid" "$is_flow" "$is_net_type" reality "$is_servername" chrome "$is_public_key")
        is_url="$is_protocol://$uuid@$is_addr:${is_public_port:-$port}?encryption=none&security=reality&flow=$is_flow&type=$is_net_type&sni=$is_servername&pbk=$is_public_key&fp=chrome#$is_node_name"
        ;;
    anytls)
        is_can_change=(0 1 4 13 14 15)
        if [[ $is_anytls_domain ]]; then
            is_info_show=(0 1 2 10 8)
            is_info_str=("$is_protocol" "$is_anytls_domain" "$port" "$password" tls)
            is_url="anytls://$password@$is_anytls_domain:$port#$is_node_name"
        else
            is_insecure=1
            is_info_show=(0 1 2 10 8 20)
            is_info_str=("$is_protocol" "$is_addr" "$port" "$password" tls true)
            is_url="anytls://$password@$is_addr:$port?insecure=1&allowInsecure=1#$is_node_name"
        fi
        ;;
    snell)
        if [[ $snell_version == 6 ]]; then
            is_can_change=(0 1 13 14 15 17 18 20)
            is_info_show=(0 1 2 22 23 25)
            is_info_str=("$is_protocol" "$is_addr" "$port" "$snell_version" "$snell_psk" "$snell_mode")
            local mode_param=
            local surge_mode=
            if [[ $snell_mode && $snell_mode != "default" ]]; then
                mode_param="&mode=$snell_mode"
                surge_mode=", mode=$snell_mode"
            fi
            is_url="snell://$snell_psk@$is_addr:$port?version=$snell_version${mode_param}#$is_node_name"
            is_surge_str="$is_node_name = snell, $is_addr, $port, psk=$snell_psk, version=$snell_version${surge_mode}"
        else
            is_can_change=(0 1 13 14 15 17 18 19)
            is_info_show=(0 1 2 22 23 24)
            is_info_str=("$is_protocol" "$is_addr" "$port" "$snell_version" "$snell_psk" "$snell_obfs_mode")
            local obfs_param=
            local surge_obfs=
            if [[ $snell_obfs_mode && $snell_obfs_mode != "none" ]]; then
                obfs_param="&obfs=$snell_obfs_mode"
                surge_obfs=", obfs=$snell_obfs_mode"
            fi
            is_url="snell://$snell_psk@$is_addr:$port?version=$snell_version${obfs_param}#$is_node_name"
            is_surge_str="$is_node_name = snell, $is_addr, $port, psk=$snell_psk, version=$snell_version${surge_obfs}"
        fi
        ;;
    direct)
        is_can_change=(0 1 7 8 13 14 15 16)
        is_info_show=(0 1 2 13 14)
        is_info_str=("$is_protocol" "$is_addr" "$port" "$door_addr" "$door_port")
        ;;
    socks)
        is_can_change=(0 1 12 4 13 14 15 16)
        is_info_show=(0 1 2 19 10)
        is_info_str=("$is_protocol" "$is_addr" "$port" "$is_socks_user" "$is_socks_pass")
        is_url="socks://$(echo -n "${is_socks_user}:${is_socks_pass}" | base64 -w 0)@${is_addr}:${port}#$is_node_name"
        ;;
    esac
    is_can_change+=(21)
    local info_cfg=${is_config_file:-$is_config_name}
    local info_outbound_display info_note
    info_outbound_display=$(current_outbound_mode_display "$info_cfg")
    [[ $info_outbound_display ]] || info_outbound_display='IPv4 优先'
    is_info_show+=(26)
    is_info_str+=("$info_outbound_display")
    info_note=$(note_get "$info_cfg")
    if [[ $info_note ]]; then
        is_info_show+=(27)
        is_info_str+=("$info_note")
    fi
    [[ $is_dont_show_info || $is_gen || $is_dont_auto_exit ]] && return # dont show info
    msg "------------- 节点信息：$is_node_name -------------"
    msg "配置文件：${is_config_file:-$is_config_name}"
    local -A info_values=()
    local info_group info_id info_label info_pad info_group_printed info_groups_shown=0
    for ((i = 0; i < ${#is_info_show[@]}; i++)); do
        info_values[${is_info_show[$i]}]=${is_info_str[$i]}
    done
    for info_group in "0 1 2 3 19 10 13 14 26 27" "4 5 6 7 15 16 17 18 11 21 22 23 24 25 8 9 20"; do
        info_group_printed=0
        for info_id in $info_group; do
            [[ ${info_values[$info_id]+set} ]] || continue
            if ((info_group_printed == 0)); then
                ((info_groups_shown++)) && msg
                info_group_printed=1
            fi
            info_label=${info_list[$info_id]}
            info_pad=$((32 - $(_display_width "$info_label")))
            ((info_pad < 1)) && info_pad=1
            msg "${info_label}$(printf '%*s' "$info_pad" '') = \e[${is_color}m${info_values[$info_id]}\e[0m"
        done
    done
    if [[ $is_url ]]; then
        msg "------------- ${info_list[12]} -------------"
        msg "\e[4;${is_color}m${is_url}\e[0m"
        [[ $is_insecure ]] && {
            warn "某些客户端如(V2rayN 等)导入URL需手动将: 跳过证书验证(allowInsecure) 设置为 true, 或打开: 允许不安全的连接"
        }
        if [[ $is_protocol != snell ]] && ! render_qrcode "$is_url"; then
            show_qrcode_link "$is_url"
        fi
    fi
    if [[ $is_surge_str ]]; then
        msg "------------- Surge 配置 -------------"
        msg "\e[${is_color}m${is_surge_str}\e[0m"
    fi
    if [[ $is_no_auto_tls ]]; then
        msg "------------- no-auto-tls INFO -------------"
        msg "端口(port): $port"
        msg "路径(path): $path"
        msg "\e[41m帮助(help)\e[0m: $(msg_ul https://github.com/ouones/one-singbox/blob/main/docs/usage.md)"
    fi
    footer_msg
}

# --- extracted from src/core.sh lines 2854-2898 ---
node_menu_has_nodes() {
    local file
    shopt -s nullglob
    for file in "$is_conf_dir"/*.json; do
        [[ ${file##*/} == relay-* || ${file##*/} =~ dynamic-port-.*-link ]] && continue
        shopt -u nullglob
        return 0
    done
    shopt -u nullglob
    return 1
}

node_menu_empty_state() {
    node_menu_has_nodes && return 1
    msg "\n暂无节点，请先添加。\n"
    menu_pause
    return 0
}

node_menu() {
    local menu_status
    while :; do
        menu_select parent is_node_action "\n请选择节点操作:\n" "添加节点" "修改节点" "查看节点" "$(_red "删除节点")"
        menu_status=$?
        [[ $menu_status == 2 ]] && return
        [[ $menu_status == 0 ]] || return 1
        case $REPLY in
        1)
            menu_action add
            ;;
        2)
            node_menu_empty_state && continue
            menu_action change
            ;;
        3)
            node_menu_empty_state && continue
            menu_action info
            ;;
        4)
            node_menu_empty_state && continue
            is_select_delete_node=1 menu_action del
            ;;
        esac
    done
}
