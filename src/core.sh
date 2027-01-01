#!/bin/bash

_core_resolve_src_dir() {
    local dir
    if [[ ${BASH_SOURCE[0]:-} ]]; then
        dir=$(dirname -- "${BASH_SOURCE[0]}")
        if [[ -f $dir/meta.sh || -f $dir/init.sh ]]; then
            printf '%s\n' "$dir"
            return 0
        fi
    fi
    if [[ ${is_sh_dir:-} && ( -f $is_sh_dir/src/meta.sh || -f $is_sh_dir/src/init.sh ) ]]; then
        printf '%s\n' "$is_sh_dir/src"
        return 0
    fi
    return 1
}

_core_src_dir=$(_core_resolve_src_dir || true)

if [[ ! ${is_init_loaded:-} ]]; then
    if [[ $_core_src_dir && -f $_core_src_dir/init.sh ]]; then
        is_init_defs_only=1 . "$_core_src_dir/init.sh"
        unset is_init_defs_only
    fi
fi

[[ ! $cmd ]] && err "未检测到受支持的包管理器 (apt-get、yum、zypper 或 apk)。"

[[ ! $is_systemd && ! $is_openrc ]] && {
    err "未检测到 systemd 或 OpenRC 服务管理器。one-singbox 依赖它们托管 sing-box 服务（启动、重启与日志维护），不会在无 init 环境下后台运行；请启用 systemd/OpenRC，或在容器中使用带 systemd 的镜像。"
}

shared_config_lock() {
    # Keep the existing lock path so concurrent processes coordinate across updates.
    local state_dir="$is_core_dir/.frontend-state"
    if [[ ${shared_config_lock_depth:-0} -gt 0 && ${shared_config_lock_fd:-} ]]; then
        shared_config_lock_depth=$((shared_config_lock_depth + 1))
        return 0
    fi
    command -v flock >/dev/null 2>&1 || { shared_config_error='缺少 flock，无法协调公共配置操作'; return 1; }
    [[ ! -L $state_dir ]] && mkdir -p "$state_dir" && [[ ! -L $state_dir && -d $state_dir ]] && chmod 700 "$state_dir" || {
        shared_config_error='无法创建或保护公共配置锁目录'; return 1;
    }
    exec {shared_config_lock_fd}>"$state_dir/lock" || { shared_config_error='无法打开公共配置锁'; return 1; }
    flock -n "$shared_config_lock_fd" || {
        exec {shared_config_lock_fd}>&-
        shared_config_error='其他公共配置操作正在进行'; return 1;
    }
    shared_config_lock_depth=1
}

shared_config_unlock() {
    if [[ $shared_config_lock_fd ]]; then
        if [[ ${shared_config_lock_depth:-1} -gt 1 ]]; then
            shared_config_lock_depth=$((shared_config_lock_depth - 1))
            return 0
        fi
        flock -u "$shared_config_lock_fd" 2>/dev/null || :
        exec {shared_config_lock_fd}>&-
        shared_config_lock_fd=
        shared_config_lock_depth=0
    fi
}

core_load_module() {
    local mod=$1
    local src_dir=${_core_src_dir:-}
    local flag="_core_loaded_${mod//[^a-zA-Z0-9_]/_}"
    [[ ${!flag:-} == 1 ]] && return 0
    if [[ ! $src_dir ]]; then
        src_dir=$(_core_resolve_src_dir) || return 1
        _core_src_dir=$src_dir
    fi
    if [[ -f $src_dir/${mod}.sh ]]; then
        . "$src_dir/${mod}.sh" || return 1
        printf -v "$flag" '%s' 1
    fi
    return 0
}

core_load_modules() {
    local mod
    for mod in qrcode-deps meta uri route sni sni-probe sni-selection sni-check node node-workflow relay; do
        core_load_module "$mod" || return 1
    done
    _core_modules_loaded=1
    unset is_core_defer_modules
    return 0
}

if [[ ${is_core_defer_modules:-0} != 1 ]]; then
    core_load_modules
fi

create_caddy_config() {
    shared_config_lock || { err "${shared_config_error:-无法获取公共配置锁}"; return 1; }
    load caddy.sh
    if ! caddy_tx_begin; then
        shared_config_unlock
        err "无法备份 Caddy 配置."
        return 1
    fi
    if [[ $is_install_caddy || ! -s $is_caddyfile ]]; then
        if ! caddy_config new || [[ ! -f $is_caddyfile ]]; then
            caddy_tx_restore
            caddy_tx_cleanup
            shared_config_unlock
            err "无法创建 Caddy 主配置文件."
            return 1
        fi
    fi
    if [[ ! $(grep -F "$is_caddy_conf" "$is_caddyfile" 2>/dev/null) ]]; then
        local caddyfile_content
        caddyfile_content=$(cat "$is_caddyfile"; printf 'import %s/*.conf\n' "$is_caddy_conf")
        if ! caddy_write_atomic "$is_caddyfile" <<<"$caddyfile_content"; then
            caddy_tx_restore
            caddy_tx_cleanup
            shared_config_unlock
            err "无法更新 Caddy 主配置文件."
            return 1
        fi
    fi
    if [[ ! -d $is_caddy_conf ]] && ! mkdir -p "$is_caddy_conf"; then
        caddy_tx_restore
        caddy_tx_cleanup
        shared_config_unlock
        err "无法创建 Caddy 配置目录."
        return 1
    fi
    local caddy_create_cfg=${is_config_name:-${is_config_file:-}}
    if [[ $caddy_create_cfg && ! $(meta_get "$caddy_create_cfg" '.caddy_https_port') ]]; then
        local caddy_create_port=${is_node_https_port:-$is_https_port}
        if ! meta_set "$caddy_create_cfg" caddy_https_port "$caddy_create_port"; then
            caddy_tx_restore
            caddy_tx_cleanup
            shared_config_unlock
            err "无法保存 Caddy 端口配置."
            return 1
        fi
    fi
    if ! caddy_config "$1" || [[ ! -s $is_caddy_conf/${host}.conf ]]; then
        caddy_tx_restore
        caddy_tx_cleanup
        shared_config_unlock
        err "无法创建 Caddy 站点配置文件."
        return 1
    fi
    if [[ $old_host && $old_host != "$host" ]] && ! caddy_sync_host_site "$old_host"; then
        caddy_tx_restore
        caddy_tx_cleanup
        shared_config_unlock
        err "无法更新旧域名 Caddy 站点配置."
        return 1
    fi
    caddy_apply_restart "Caddy 配置已更新" || {
        shared_config_unlock
        return 1
    }
    shared_config_unlock
}

rebuild_runtime_config() {
    local candidate_config
    shared_config_lock || { err "${shared_config_error:-无法获取公共配置锁}"; return 1; }
    is_log='log:{output:"/var/log/'$is_core'/access.log",level:"info","timestamp":true}'
    is_dns='dns:{}'
    is_ntp='ntp:{"enabled":true,"server":"time.apple.com"},'
    if [[ -f $is_config_json ]]; then
        [[ $(jq .ntp.enabled "$is_config_json") != "true" ]] && is_ntp=
    else
        [[ ! $is_ntp_on ]] && is_ntp=
    fi
    is_outbounds='outbounds:[{tag:"direct",type:"direct"}]'
    is_server_config_json=$(jq "{$is_log,$is_dns,$is_ntp$is_outbounds}" <<<{})
    candidate_config=$(mktemp "$is_config_json.rebuild.XXXXXX") || { shared_config_unlock; err "无法创建候选公共配置"; return 1; }
    printf '%s\n' "$is_server_config_json" >"$candidate_config" || { rm -f "$candidate_config"; shared_config_unlock; err "无法写入候选公共配置"; return 1; }
    if ! sync_runtime_node_outbound_modes "$candidate_config" "$is_config_json" "$is_conf_dir" 1; then
        rm -f "$candidate_config"
        shared_config_unlock
        err "节点代理路由同步失败: ${runtime_sync_error:-未知错误}"
        return 1
    fi
    rm -f "$candidate_config"
    shared_config_unlock
    manage_restart_checked "" "公共配置已更新" || return 1
}

install_caddy() {
    _green "\n安装 Caddy 实现自动配置 TLS.\n"
    load download.sh
    download caddy
    load systemd.sh
    install_service caddy &>/dev/null
    is_caddy=1
    _green "安装 Caddy 成功.\n"
}

reinstall_script() {
    is_install_sh=$(cat "$is_sh_dir/install.sh")
    uninstall || return $?
    bash <<<"$is_install_sh" || return 1
    if [[ ${is_interactive_operation:-0} == 1 ]]; then
        msg "正在重新加载新版本面板...\n"
        return "$is_reload_exit_code"
    fi
}

protocol_list=(
    VLESS-REALITY
    VLESS-HTTP2-REALITY
    VLESS-WS-TLS
    VLESS-HTTP2-TLS
    VLESS-HTTPUpgrade-TLS
    Shadowsocks
    Trojan
    Trojan-WS-TLS
    Trojan-HTTP2-TLS
    Trojan-HTTPUpgrade-TLS
    VMess-TCP
    VMess-WS
    VMess-HTTP
    VMess-QUIC
    VMess-WS-TLS
    VMess-HTTP2-TLS
    VMess-HTTPUpgrade-TLS
    Snell
    AnyTLS
    TUIC
    Hysteria2
    SOCKS5
)
ss_method_list=(
    aes-128-gcm
    aes-256-gcm
    chacha20-ietf-poly1305
    xchacha20-ietf-poly1305
    2022-blake3-aes-128-gcm
    2022-blake3-aes-256-gcm
    2022-blake3-chacha20-poly1305
)
mainmenu=(
    "节点管理"
    "端口转发"
    "内核服务"
    "软件更新"
    "系统工具"
    "帮助与反馈"
    "关于"
    "卸载"
)
info_list=(
    "协议（protocol）"
    "地址（address）"
    "端口（port）"
    "用户 ID（UUID）"
    "传输方式（network）"
    "传输类型（type）"
    "主机名（host）"
    "路径（path）"
    "传输层安全（TLS）"
    "应用层协议协商（ALPN）"
    "密码（password）"
    "加密方式（encryption）"
    "分享链接"
    "目标地址"
    "目标端口"
    "流控（flow）"
    "SNI（serverName）"
    "指纹（fingerprint）"
    "公钥（public_key）"
    "用户名"
    "跳过证书验证（allowInsecure）"
    "拥塞控制（congestion_control）"
    "Snell 版本（version）"
    "PSK"
    "Snell 混淆模式（obfs_mode）"
    "Snell 运行模式（mode）"
    "节点出站"
    "备注"
)
change_labels=(
    "更换协议"
    "更改监听端口"
    "更改域名"
    "更改路径"
    "更改密码"
    "更改 UUID"
    "更改加密方式"
    "更改目标地址"
    "更改目标端口"
    "更改密钥"
    "更改 SNI"
    "更改反向代理域名"
    "更改用户名"
    "更改节点名称"
    "更改节点出站方式"
    "更改分享地址"
    "查看分享链接"
    "更改 PSK"
    "更改 Snell 版本"
    "更改 Snell 混淆模式"
    "更改 Snell 运行模式"
    "更改备注"
)
# shuf fallback for systems without shuf (e.g., Alpine BusyBox)
if ! type -P shuf &>/dev/null; then
    shuf() {
        local min max n
        while [[ $# -gt 0 ]]; do
            case $1 in
            -i) IFS=- read min max <<<"$2"; shift 2 ;;
            -n) n=$2; shift 2 ;;
            -n[0-9]*) n=${1#-n}; shift ;;
            *) shift ;;
            esac
        done
        echo $(( RANDOM % (max - min + 1) + min ))
    }
fi

is_random_ss_method=${ss_method_list[$(shuf -i 4-6 -n1)]} # random only use ss2022

msg() {
    echo -e "$@"
}

msg_ul() {
    echo -e "\e[4m$*\e[0m"
}

# Display width for CJK-aware padding: ASCII counts 1, other characters count 2.
_display_width() {
    local s=$1 i byte width=0
    local LC_ALL=C
    for ((i = 0; i < ${#s}; i++)); do
        byte=$(printf '%d' "'${s:i:1}")
        if ((byte < 128)); then
            width=$((width + 1))
        elif ((byte >= 192)); then
            width=$((width + 2))
        fi
    done
    printf '%s' "$width"
}

# Read interactive input. During a menu operation the operation subprocess exits
# immediately on Ctrl+C so no later form step or business action can run.
interactive_read() {
    local read_ifs="${IFS-$' \t\n'}"$'\r'
    local IFS=$read_ifs previous_int status
    if [[ ${is_interactive_operation:-0} != 1 ]]; then
        builtin read "$@"
        return
    fi
    interactive_input_active=1
    previous_int=$(trap -p INT)
    trap 'exit 130' INT
    [[ $interactive_cancel_requested ]] && exit 130
    builtin read "$@"
    status=$?
    interactive_input_active=
    if [[ $previous_int ]]; then
        eval "$previous_int"
    else
        trap - INT
    fi
    return "$status"
}

# Read a form field. When the input stream ends (Ctrl+D / EOF) the current flow
# aborts instead of re-prompting forever on empty replies.
form_read() {
    interactive_read "$@" && return 0
    msg '\n输入已结束，已取消当前操作。'
    [[ ${is_interactive_operation:-0} == 1 ]] && exit 1
    return 1
}

# Leave a form input without writing anything. An interactive menu session aborts
# the running operation exactly like Ctrl+C; any other session ends the command
# with a failure so no later form step or business action can run.
form_cancel() {
    if [[ ${is_form_cancel_return:-0} == 1 ]]; then
        msg '\n已取消当前操作，未改动任何配置。'
        return 2
    fi
    if [[ ${is_interactive_operation:-0} == 1 ]]; then
        exit 130
    fi
    msg '\n已取消当前操作，未改动任何配置。'
    [[ $is_dont_auto_exit ]] && return 1
    exit 1
}

# Node name inputs keep the established contract that 0 is a literal name, so
# the shared 0-cancel token must not swallow it on those pages.
form_literal_zero_allowed() {
    case $1 in
    node_name | is_new_name | is_custom_node_name) return 0 ;;
    esac
    return 1
}

# Every manual form page names its cancel commands right above the prompt.
form_cancel_tip() {
    if [[ $1 == literal_zero ]]; then
        msg "提示：输入 q 或按 Ctrl+C 取消当前操作，不会改动任何配置；本页输入 0 会直接作为名称保存。"
    else
        msg "提示：输入 0 或 q 取消当前操作（Ctrl+C 同效），不会改动任何配置。"
    fi
}

run_interactive_operation() {
    local previous_int status
    previous_int=$(trap -p INT)
    trap ':' INT
    is_interactive_operation=1
    interactive_cancel_requested=
    (
        trap 'interactive_cancel_requested=1; [[ $interactive_input_active ]] && exit 130' INT
        "$@"
    )
    status=$?
    is_interactive_operation=
    if [[ $status == 130 ]]; then
        msg '\n已取消当前操作\n'
        menu_pause
    fi
    if [[ $previous_int ]]; then
        eval "$previous_int"
    else
        trap - INT
    fi
    [[ $status == 130 ]] && return 2
    return "$status"
}

# confirm a high-risk action; Enter (or any non-y answer) cancels.
confirm_action() {
    local answer IFS=
    echo -ne "$1 [y/N]: "
    interactive_read -r answer
    [[ $answer == y || $answer == Y ]]
}

confirm_exact_yes() {
    local answer IFS=
    echo -ne "$1 [仅输入 YES 确认]: "
    interactive_read -r answer
    [[ $answer == YES ]]
}

menu_system_impact() {
    local object=$1 impact=$2 restart_core=$3
    shift 3
    msg "\n------------- 系统影响确认 -------------"
    msg "操作对象：$object"
    msg "主要影响：$impact"
    msg "是否重启核心：$restart_core"
    if ! confirm_action "确认执行上述操作"; then
        msg "已取消。"
        return 2
    fi
    "$@"
}

show_list() {
    PS3=''
    COLUMNS=1
    select i in "$@"; do echo; done </dev/null &
    wait
    # i=0
    # for v in "$@"; do
    #     ((i++))
    #     echo "$i) $v"
    # done
    # echo

}

# ask input a string or pick a option for list.
ask() {
    local outbound_display=
    local is_secret_input=
    local ask_status=0
    case $1 in
    set_ss_method)
        is_tmp_list=("${ss_method_list[@]}")
        is_default_arg=$is_random_ss_method
        is_opt_msg="\n选择加密方式:\n"
        is_opt_input_msg="(默认\e[92m $is_default_arg\e[0m):"
        is_ask_set=ss_method
        ;;
    set_outbound_mode)
        is_tmp_list=("IPv6 优先" "IPv4 优先" "仅 IPv4" "仅 IPv6" "Shadowsocks 代理出站" "VLESS 代理出站")
        outbound_display=$(current_outbound_mode_display "$is_config_file")
        is_ask_set=is_outbound_mode
        ;;
    string)
        is_ask_set=$2
        is_opt_input_msg=$3
        ;;
    list)
        is_ask_set=$2
        if [[ ! $is_tmp_list ]]; then
            read -ra is_tmp_list <<<"$3"
        fi
        is_opt_msg=$4
        is_opt_input_msg=$5
        ;;
    esac
    case $is_ask_set in
    *pass* | *psk* | *private_key* | *uuid* | *token* | *secret*) is_secret_input=1 ;;
    esac
    if [[ $is_ask_set == is_outbound_mode ]]; then
        printf '\n当前节点出站方式: %s\n' "$outbound_display"
        msg "直连可选 IPv6 优先、IPv4 优先、仅 IPv4 或仅 IPv6；代理出站可选 Shadowsocks 或 VLESS。"
        printf '\n选择节点出站方式:\n'
    else
        msg "$is_opt_msg"
    fi
    [[ ! $is_opt_input_msg ]] && is_opt_input_msg="请输入选项编号 [\e[91m1-${#is_tmp_list[@]}\e[0m]:"
    [[ $is_tmp_list ]] && show_list "${is_tmp_list[@]}"
    if form_literal_zero_allowed "$is_ask_set"; then
        form_cancel_tip literal_zero
    else
        form_cancel_tip
    fi
    while :; do
        echo -ne "$is_opt_input_msg"
        if [[ $is_secret_input ]]; then
            form_read -rs REPLY || { ask_status=1; break; }
            echo
        else
            form_read -r REPLY || { ask_status=1; break; }
        fi
        if [[ $REPLY == q || $REPLY == Q ]]; then
            form_cancel
            ask_status=1
            break
        fi
        if [[ $REPLY == 0 ]] && ! form_literal_zero_allowed "$is_ask_set"; then
            form_cancel
            ask_status=1
            break
        fi
        [[ ! $REPLY && $is_default_arg ]] && export "$is_ask_set=$is_default_arg" && break
        if [[ ! $is_tmp_list ]]; then
            [[ $(grep port <<<"$is_ask_set") ]] && {
                [[ ! $(is_test port "$REPLY") ]] && {
                    msg "$is_err 请输入正确的端口, 可选(1-65535)"
                    continue
                }
                if [[ $(is_test port_used "$REPLY") && $is_ask_set != 'door_port' ]]; then
                    msg "$is_err 无法使用 ($REPLY) 端口."
                    continue
                fi
            }
            [[ $(grep path <<<"$is_ask_set") && ! $(is_test path "$REPLY") ]] && {
                [[ ! $tmp_uuid ]] && get_uuid
                msg "$is_err 请输入正确的路径, 例如: /$tmp_uuid"
                continue
            }
            [[ $(grep host <<<"$is_ask_set") && ! $(is_test domain "$REPLY") ]] && {
                msg "$is_err 请输入正确的域名, 例如: example.com"
                continue
            }
            [[ $(grep uuid <<<"$is_ask_set") && ! $(is_test uuid "$REPLY") ]] && {
                [[ ! $tmp_uuid ]] && get_uuid
                msg "$is_err 请输入正确的 UUID, 例如: $tmp_uuid"
                continue
            }
            [[ $(grep ^y$ <<<"$is_ask_set") ]] && {
                [[ $(grep -i ^y$ <<<"$REPLY") ]] && break
                msg "请输入 y 确认，或按 Ctrl+C 取消。"
                continue
            }
            if [[ $REPLY ]]; then
                export "$is_ask_set=$REPLY"
                if [[ $is_secret_input ]]; then
                    msg "已设置（输入内容已隐藏）"
                else
                    msg "使用: ${!is_ask_set}"
                fi
                break
            fi
        else
            if [[ $(is_test number "$REPLY") ]]; then
                if [[ $is_ask_set == is_outbound_mode ]]; then
                    case $REPLY in
                    1) is_ask_result="V6优先" ;;
                    2) is_ask_result="V4优先" ;;
                    3) is_ask_result="仅V4" ;;
                    4) is_ask_result="仅V6" ;;
                    5) is_ask_result="SS 出站" ;;
                    6) is_ask_result="VLESS 出站" ;;
                    esac
                else
                    is_ask_result=${is_tmp_list[$REPLY - 1]}
                fi
            fi
            if [[ $is_ask_result ]]; then
                export "$is_ask_set=$is_ask_result"
                if [[ $is_ask_set == is_outbound_mode ]]; then
                    msg "选择: ${is_tmp_list[$REPLY - 1]}"
                else
                    msg "选择: ${!is_ask_set}"
                fi
                break
            fi
        fi

        if [[ $is_tmp_list ]]; then
            msg "$is_err 输入无效，请输入 1-${#is_tmp_list[@]} 中的编号。"
        else
            msg "$is_err 输入无效，请按提示重新输入。"
        fi
    done
    unset is_opt_msg is_opt_input_msg is_tmp_list is_ask_result is_default_arg
    return "$ask_status"
}

# uninstall
uninstall() {
    local uninstall_scope="将删除 sing-box 程序、服务和配置，日志维护服务及日志，以及 one-singbox 程序、脚本和快捷命令" uninstall_choice_status
    if [[ $is_caddy ]]; then
        menu_select parent is_do_uninstall "\n请选择卸载范围:\n" "仅卸载内核与脚本（保留 Caddy）" "全部卸载（含 Caddy）"
        uninstall_choice_status=$?
        [[ $uninstall_choice_status == 2 ]] && return 2
        [[ $uninstall_choice_status == 0 ]] || return 1
        if [[ $is_do_uninstall == '全部卸载（含 Caddy）' ]]; then
            confirm_exact_yes "$uninstall_scope；还将删除 Caddy 服务、程序及整个 /etc/caddy 安装和配置目录。确认卸载" || { msg "已取消卸载。"; return 2; }
        else
            confirm_exact_yes "$uninstall_scope。Caddy 服务、程序及 /etc/caddy 安装和配置目录保留，不删除。确认卸载" || { msg "已取消卸载。"; return 2; }
        fi
    else
        confirm_exact_yes "$uninstall_scope。Caddy 未安装，不涉及 Caddy 删除。确认卸载" || { msg "已取消卸载。"; return 2; }
    fi
    manage stop &>/dev/null
    manage disable &>/dev/null
    load log.sh
    log_limit_remove
    rm -rf "$is_core_dir" "$is_log_dir" "$is_sh_bin" "${is_sh_bin/$is_core/sb}"
    if [[ $is_systemd ]]; then
        rm -f "/lib/systemd/system/$is_core.service"
    elif [[ $is_openrc ]]; then
        rm -f "/etc/init.d/$is_core"
    fi
    sed -i "/$is_core/d" /root/.bashrc
    # uninstall caddy only when the full-removal scope was selected
    if [[ $is_do_uninstall == '全部卸载（含 Caddy）' ]]; then
        manage stop caddy &>/dev/null
        manage disable caddy &>/dev/null
        if [[ $is_systemd ]]; then
            rm -rf "$is_caddy_dir" "$is_caddy_bin" /lib/systemd/system/caddy.service
        elif [[ $is_openrc ]]; then
            rm -rf "$is_caddy_dir" "$is_caddy_bin" /etc/init.d/caddy
        fi
    fi
    [[ $is_install_sh ]] && return # reinstall
    _green "\n卸载完成!"
    msg "脚本哪里需要完善? 请反馈"
    msg "反馈问题) $(msg_ul "https://github.com/${is_sh_repo}/issues")\n"
}

# manage run status
manage() {
    [[ $is_dont_auto_exit ]] && return
    case $1 in
    1 | start)
        is_do=start
        ;;
    2 | stop)
        is_do=stop
        ;;
    3 | r | restart)
        is_do=restart
        ;;
    *)
        is_do=$1
        ;;
    esac
    case $2 in
    caddy) is_do_name=caddy ;;
    *) is_do_name=$is_core ;;
    esac
    if [[ $is_systemd ]]; then
        systemctl "$is_do" "$is_do_name" 2>/dev/null
    elif [[ $is_openrc ]]; then
        case $is_do in
        enable)
            rc-update add "$is_do_name" default 2>/dev/null
            ;;
        disable)
            rc-update del "$is_do_name" default 2>/dev/null
            ;;
        *)
            rc-service "$is_do_name" "$is_do" 2>/dev/null
            ;;
        esac
    fi
}

# Lightweight restart wrapper with context-aware error diagnostics and log hints.
# Transactional node lifecycle operations use manage_restart_confirmed (src/route.sh) instead.
manage_restart_checked() {
    local service_arg=${1:-} context=${2:-}
    local service_name=${is_core_name:-sing-box} unit_name=${is_core:-sing-box}
    local log_hint='请查看服务日志'
    if [[ $service_arg == caddy ]]; then
        service_name=Caddy
        unit_name=caddy
    fi
    if manage restart ${service_arg:+"$service_arg"}; then
        return 0
    fi
    if [[ $is_systemd ]]; then
        log_hint="查看服务日志：journalctl -u ${unit_name}.service -n 100 --no-pager"
    elif [[ $is_openrc && $unit_name == "${is_core:-sing-box}" ]]; then
        log_hint="查看服务错误日志：tail -n 100 ${is_log_dir:-/var/log/${is_core:-sing-box}}/error.log"
    elif [[ $is_openrc ]]; then
        log_hint='请查看 OpenRC 服务日志（logread，或 /var/log/messages）'
    fi
    if [[ $context ]]; then
        err "${context}，但 ${service_name} 服务重启失败，请检查服务状态（${log_hint}）。"
    else
        err "${service_name} 服务重启失败，请检查服务状态（${log_hint}）。"
    fi
    return 1
}

service_action_result() {
    local action=$1 service=${2:-$is_core} service_arg=${2:-} action_label expected_state action_status service_state service_status_text service_label service_status_color
    case $action in
        start) action_label=启动; expected_state=running ;;
        stop) action_label=停止; expected_state=stopped ;;
        r | restart) action=restart; action_label=重启; expected_state=running ;;
        *) return 2 ;;
    esac

    if manage "$action" "$service_arg"; then
        action_status=0
    else
        action_status=$?
    fi

    if [[ $service == "$is_core" ]]; then
        core_status_read
        service_state=$is_core_state
    else
        service_status_read "$service"
        service_state=$is_service_state
    fi
    service_label=$service
    [[ $service == "$is_core" ]] && service_label=$is_core_name
    [[ $service == caddy ]] && service_label=Caddy
    case $service_state in
        running) service_status_text='运行中'; service_status_color=$(_green "$service_status_text") ;;
        stopped) service_status_text='已停止'; service_status_color=$(_red "$service_status_text") ;;
        failed) service_status_text='启动失败'; service_status_color=$(_red "$service_status_text") ;;
        *) service_status_text='状态读取失败'; service_status_color=$(_red "$service_status_text") ;;
    esac

    if [[ $service_state == unknown ]]; then
        msg "无法确认 ${service_label} 当前状态（$service_status_color）；未报告${action_label}成功。"
    elif [[ $service_state == "$expected_state" && $action_status == 0 ]]; then
        msg "${action_label}服务成功：已确认 ${service_label} 当前状态为$service_status_color。"
        return 0
    elif [[ $service_state == "$expected_state" ]]; then
        msg "${action_label}服务命令返回失败，但已确认 ${service_label} 当前状态为$service_status_color。"
    else
        msg "${action_label}服务未达到目标状态：${service_label} 当前状态为$service_status_color。"
    fi
    if [[ $is_systemd ]]; then
        msg "查看服务日志：journalctl -u ${service}.service -n 100 --no-pager"
    elif [[ $is_openrc && $service == "$is_core" ]]; then
        msg "查看服务错误日志：tail -n 100 ${is_log_dir:-/var/log/$is_core}/error.log"
    elif [[ $is_openrc ]]; then
        msg "请查看 OpenRC 服务日志（logread，或 /var/log/messages）。"
    else
        msg "请从服务管理菜单选择“查看日志”，检查服务运行日志。"
    fi
    return 1
}





# Internal exit code: a successful interactive script update must reload the new panel.
is_reload_exit_code=75

# update core, sh, caddy
update() {
    case $1 in
    1 | core | "$is_core")
        [[ ${is_core_ver:-} ]] || init_core_ver
        is_update_name=core
        is_show_name=$is_core_name
        is_run_ver=v${is_core_ver##* }
        is_update_repo=$is_core_repo
        ;;
    2 | sh)
        is_update_name=sh
        is_show_name="$is_script_name 脚本"
        is_run_ver=$is_sh_ver
        is_update_repo=$is_sh_repo
        ;;
    3 | caddy)
        [[ ! $is_caddy ]] && { err "不支持更新 Caddy."; return 1; }
        is_update_name=caddy
        is_show_name="Caddy"
        is_run_ver=$is_caddy_ver
        is_update_repo=$is_caddy_repo
        ;;
    *)
        err "无法识别 ($1), 请使用: $is_core update [core | sh | caddy] [ver]"
        return 1
        ;;
    esac
    if [[ $is_update_name == 'sh' ]]; then
        qrcode_dependency_install || :
    fi
    if [[ $2 ]]; then
        if [[ $is_update_name == 'sh' ]]; then
            is_new_ver=$2
        else
            is_new_ver=v${2#v}
        fi
    fi
    [[ $is_run_ver == "$is_new_ver" ]] && {
        msg "\n自定义版本和当前 $is_show_name 版本一样, 无需更新.\n"
        return 0
    }
    load download.sh
    if [[ $is_new_ver ]]; then
        msg "\n使用自定义版本更新 $is_show_name: $(_green "$is_new_ver")\n"
    else
        get_latest_version "$is_update_name"
        [[ $is_run_ver == "$latest_ver" ]] && {
            msg "\n$is_show_name 当前已经是最新版本了.\n"
            return 0
        }
        msg "\n发现 $is_show_name 新版本: $(_green "$latest_ver")\n"
        is_new_ver=$latest_ver
    fi
    download "$is_update_name" "$is_new_ver"
    case $is_update_name in
    sh)
        if [[ -f $is_config_json ]] && ! "$is_sh_bin" __post-update; then
            err "脚本更新后配置迁移失败，已安装新脚本但配置尚未完成同步。请运行: sb fix-config.json"
            return 1
        fi
        ;;
    core)
        if ! migrate_runtime_config; then
            err "内核更新后配置校验发现异常，已阻断内核重启以防服务故障。请检查配置或运行: sb fix-config.json"
            return 1
        fi
        ;;
    esac
    if [[ $is_update_name == core || $is_update_name == caddy ]]; then
        if [[ $is_update_name == core ]]; then
            load systemd.sh
            core_service_memory_limit_sync
        fi
        if ! manage restart "$is_update_name"; then
            err "$is_show_name 更新后服务重启失败，请检查服务状态."
            return 1
        fi
    fi
    msg "更新成功, 当前 $is_show_name 版本: $(_green "$is_new_ver")\n"
    msg "$(_green "请查看更新说明: https://github.com/$is_update_repo/releases/tag/$is_new_ver")\n"
    if [[ $is_update_name == 'sh' && ${is_interactive_operation:-0} == 1 ]]; then
        msg "正在重新加载新版本面板...\n"
        return "$is_reload_exit_code"
    fi
}

# Read one menu line without ending the panel session on Ctrl+C. The read runs
# in a subshell whose SIGINT aborts only that prompt, so the caller can step back
# to its parent menu instead of terminating the whole session.
menu_read_cancelable() {
    local var=$1 answer read_status previous_int
    previous_int=$(trap -p INT)
    trap ':' INT
    answer=$( (trap 'exit 130' INT; interactive_read -r line || exit 1; printf '%s' "${line-}") )
    read_status=$?
    if [[ $previous_int ]]; then
        eval "$previous_int"
    else
        trap - INT
    fi
    printf -v "$var" '%s' "$answer"
    return "$read_status"
}

menu_pause() {
    printf '\n按回车返回菜单。\n'
    menu_read_cancelable REPLY
    return 0
}

menu_action() {
    local action_status
    run_interactive_operation "$@"
    action_status=$?
    [[ $action_status == "$is_reload_exit_code" ]] && exec "$is_sh_bin"
    [[ $action_status == 2 ]] || menu_pause
    return "$action_status"
}

menu_select() {
    local menu_kind=$1 menu_var=$2 menu_prompt=$3 menu_has_parent= menu_default=${is_default_arg:-} menu_index menu_read_status
    local menu_arg menu_has_groups= menu_item_count= menu_item_width=1 menu_render_line
    local -a menu_items=() menu_render_lines=()
    shift 3
    [[ $menu_kind == parent ]] && menu_has_parent=1
    for menu_arg in "$@"; do
        if [[ $menu_arg == '--' ]]; then
            menu_has_groups=1
            menu_render_lines+=('')
            continue
        fi
        menu_item_count=$((menu_item_count + 1))
        menu_items+=("$menu_arg")
        menu_render_lines+=("$menu_item_count|$menu_arg")
    done
    menu_item_width=${#menu_item_count}
    while :; do
        msg "$menu_prompt"
        is_tmp_list=("${menu_items[@]}")
        if [[ $menu_has_groups ]]; then
            for menu_render_line in "${menu_render_lines[@]}"; do
                if [[ ! $menu_render_line ]]; then
                    msg
                    continue
                fi
                printf '%*d) %s\n' "$menu_item_width" "${menu_render_line%%|*}" "${menu_render_line#*|}"
            done
        else
            show_list "${is_tmp_list[@]}"
        fi
        if [[ $menu_has_parent ]]; then
            msg "0) 返回上级"
        else
            msg "0) 退出"
        fi
        if [[ $menu_has_parent && $menu_default ]]; then
            echo -ne "请输入选项编号 [\e[91m0-${#is_tmp_list[@]}\e[0m] (0 返回上级，回车默认 $menu_default):"
        elif [[ $menu_has_parent ]]; then
            echo -ne "请输入选项编号 [\e[91m0-${#is_tmp_list[@]}\e[0m] (0 返回上级):"
        else
            echo -ne "请输入选项编号 [\e[91m0-${#is_tmp_list[@]}\e[0m] (0 退出):"
        fi
        if [[ $menu_has_parent && ${is_interactive_operation:-0} != 1 ]]; then
            # Ctrl+C in a nested menu steps back to the parent menu, never quits.
            menu_read_cancelable REPLY
            menu_read_status=$?
            [[ $menu_read_status == 130 ]] && { unset is_tmp_list; return 2; }
            [[ $menu_read_status == 0 ]] || { unset is_tmp_list; return 1; }
        else
            interactive_read -r REPLY || { unset is_tmp_list; return 1; }
        fi
        if [[ $menu_has_parent && ! $REPLY && $menu_default ]]; then
            for menu_index in "${!is_tmp_list[@]}"; do
                if [[ ${is_tmp_list[menu_index]} == "$menu_default" ]]; then
                    REPLY=$((menu_index + 1))
                    break
                fi
            done
        fi
        if [[ $menu_has_parent ]]; then
            if [[ $REPLY == 0 ]]; then
                export "$menu_var="
                unset is_tmp_list
                return 2
            fi
        else
            case $REPLY in
            0)
                unset is_tmp_list
                return 3
                ;;
            '')
                msg "已在主菜单"
                unset is_tmp_list
                return 4
                ;;
            esac
        fi
        if [[ $REPLY =~ ^[1-9][0-9]*$ ]] && ((REPLY <= ${#is_tmp_list[@]})); then
            export "$menu_var=${is_tmp_list[REPLY - 1]}"
            msg "选择: ${!menu_var}"
            unset is_tmp_list
            return 0
        fi
        msg "$is_err 输入无效，请输入 0-${#is_tmp_list[@]} 中的编号。"
    done
}


service_menu() {
    local menu_status=0 action_status choice_status
    while :; do
        core_status_read
        msg "\n当前状态：$is_core_status（sing-box ${is_core_ver:-未知}）"
        menu_select parent is_service_action "\n请选择内核服务操作:\n" "查看运行状态" "启动服务" "停止服务" "重启服务" "查看日志"
        choice_status=$?
        [[ $choice_status == 2 ]] && return "$menu_status"
        [[ $choice_status == 0 ]] || return 1
        case $REPLY in
        1)
            core_status_read
            msg "\nsing-box 内核：$is_core_status (版本 $is_core_ver)"
            [[ $is_caddy ]] && msg "Caddy：$is_caddy_status (版本 $is_caddy_ver)"
            msg "服务状态仅反映服务管理器结果，不代表外网连通性。"
            menu_pause
            ;;
        2)
            menu_action service_action_result start
            action_status=$?
            menu_status=$action_status
            ;;
        3)
            menu_action menu_system_impact "sing-box 内核服务（停止）" "停止监听并中断所有节点连接" "否（执行后保持停止）" service_action_result stop
            action_status=$?
            menu_status=$action_status
            ;;
        4)
            menu_action menu_system_impact "sing-box 内核服务（重启）" "短暂中断所有节点连接后重新加载配置" "是" service_action_result restart
            action_status=$?
            menu_status=$action_status
            ;;
        5)
            load log.sh
            is_terminal_log_view=1
            log_set
            action_status=$?
            unset is_terminal_log_view
            [[ $action_status == 130 ]] || menu_pause
            ;;
        esac
    done
}

update_menu() {
    local choice_status
    while :; do
        msg "\n当前版本：sing-box ${is_core_ver:-未知} · 脚本 ${is_sh_ver:-未知}"
        [[ $is_caddy ]] && msg "Caddy：${is_caddy_ver:-未知}"
        is_tmp_list=("更新 sing-box 内核" "更新 one-singbox 脚本")
        [[ $is_caddy ]] && is_tmp_list+=("更新 Caddy")
        menu_select parent is_do_update "\n请选择要更新的组件:\n" "${is_tmp_list[@]}"
        choice_status=$?
        [[ $choice_status == 2 ]] && return
        [[ $choice_status == 0 ]] || return 1
        case $REPLY in
        1)
            menu_action menu_system_impact "sing-box 内核" "下载并替换 sing-box 内核程序，保留现有配置" "是" update 1
            ;;
        2)
            menu_action menu_system_impact "one-singbox 脚本" "下载并替换 one-singbox 脚本，不改 sing-box 配置" "否" update 2
            ;;
        3)
            menu_action menu_system_impact "Caddy" "下载并替换 Caddy 程序并重启 Caddy，不改 sing-box 配置" "否" update caddy
            ;;
        esac
    done
}

system_tools_menu() {
    local choice_status
    while :; do
        is_tmp_list=("配置 DNS" "设置日志上限" "启用 BBR" "屏蔽回国流量（$(block_cn_status_text)）" "--" "REALITY SNI 测速优选与四重体检" "--" "$(_red "重装脚本")")
        if menu_select parent is_system_tool "\n请选择系统工具操作:\n" "${is_tmp_list[@]}"; then
            choice_status=0
        else
            choice_status=$?
        fi
        [[ $choice_status == 2 ]] && return
        [[ $choice_status == 0 ]] || return 1
        case $REPLY in
        1)
            load dns.sh
            menu_action dns_set
            ;;
        2)
            menu_action log_limit_set
            ;;
        3)
            load bbr.sh
            menu_action menu_system_impact "系统内核拥塞控制（BBR）" "修改 /etc/sysctl.conf 中的拥塞控制与队列设置" "否" _try_enable_bbr
            ;;
        4)
            if block_cn_is_enabled; then
                menu_action menu_system_impact "停用屏蔽回国流量（block-cn）" "移除启用标记并重写运行时路由，恢复原有出站规则" "是" block_cn_menu_toggle
            else
                menu_action menu_system_impact "启用屏蔽回国流量（block-cn）" "写入启用标记并按官方 @cn 规则集重写运行时路由" "是" block_cn_menu_toggle
            fi
            ;;
        5)
            menu_action sni_check_interactive
            ;;
        6)
            menu_action get reinstall
            ;;
        esac
    done
}

# Main menu; 0 exits and empty input redraws it.
is_main_menu() {
    local is_log_usage_limit is_log_usage_bytes menu_status action_status
    while :; do
        if ! qrcode_dependency_checked; then
            qrcode_dependency_install || :
        fi
        core_status_read
        load log.sh
        is_log_usage_limit=$(log_limit_read)
        msg "\n------------- $is_script_name script $is_sh_ver by $author -------------"
        msg "sing-box 内核：$is_core_ver ($is_core_status)"
        msg "系统环境：$(system_distro_name) / init 模式：$(init_system_name)"
        if is_log_usage_bytes=$(log_usage_read); then
            msg "节点数量：$(node_count) | 日志占用：$(awk -v bytes="$is_log_usage_bytes" 'BEGIN { printf "%.2f", bytes / 1048576 }') MB / 上限 $is_log_usage_limit MB"
        else
            msg "节点数量：$(node_count) | 日志占用：暂不可用 / 上限 $is_log_usage_limit MB"
        fi
        case ${is_core_state:-} in
        running) ;;
        stopped) msg "$(_red "服务已停止，进入 3) 内核服务 启动")" ;;
        failed) msg "$(_red "服务启动失败，进入 3) 内核服务 查看运行状态")" ;;
        *)
            [[ ${is_core_stop:-} ]] && msg "$(_red "服务状态读取失败，进入 3) 内核服务 查看运行状态")"
            ;;
        esac
        is_main_start=1
        if menu_select root is_main_pick "" \
            "${mainmenu[0]}" "${mainmenu[1]}" "--" \
            "${mainmenu[2]}" "${mainmenu[3]}" "${mainmenu[4]}" "--" \
            "${mainmenu[5]}" "${mainmenu[6]}" "$(_red "${mainmenu[7]}")"; then
            menu_status=0
        else
            menu_status=$?
        fi
        [[ $menu_status == 3 ]] && return
        [[ $menu_status == 4 ]] && continue
        [[ $menu_status == 0 ]] || return 1
        case $REPLY in
        1) node_menu ;;
        2) relay_menu ;;
        3) service_menu ;;
        4) update_menu ;;
        5) system_tools_menu ;;
        6) msg "\n命令行帮助"; load help.sh; show_help; menu_pause ;;
        7) load help.sh; about; menu_pause ;;
        8)
            # 卸载成功后脚本与菜单依赖已被移除，直接结束本次交互会话。
            run_interactive_operation uninstall
            action_status=$?
            [[ $action_status == 0 ]] && return
            [[ $action_status == 2 ]] || menu_pause
            ;;
        esac
    done
}

# check prefer args, if not exist prefer args and show main menu
main() {
    require_root_for_system_exec || return 1
    if [[ ${is_core_defer_modules:-0} == 1 ]]; then
        case ${1:-} in
        h | help | --help | v | ver | version | s | status | start | stop | r | restart | \
        bin | pbk | check | completion | format | generate | geoip | geosite | merge | rule-set | run | tools | bbr | log)
            ;;
        *)
            core_load_modules
            ;;
        esac
    fi
    local fix_all_locked=
    [[ ! $1 ]] && {
        is_main_menu
        return
    }
    case $1 in
    a | add | gen | no-auto-tls)
        [[ $1 == 'gen' ]] && is_gen=1
        [[ $1 == 'no-auto-tls' ]] && is_no_auto_tls=1
        add "${@:2}"
        ;;
    bin | pbk | check | completion | format | generate | geoip | geosite | merge | rule-set | run | tools)
        is_run_command=$1
        if [[ $1 == 'bin' ]]; then
            "$is_core_bin" "${@:2}"
        elif [[ $is_run_command == 'pbk' ]]; then
            "$is_core_bin" generate reality-keypair "${@:2}"
        else
            "$is_core_bin" "$is_run_command" "${@:2}"
        fi
        ;;
    bbr)
        load bbr.sh
        _try_enable_bbr
        ;;
    block-cn)
        block_cn_cli "${@:2}"
        ;;
    c | config | change)
        is_change_id=
        change "${@:2}"
        ;;
    # client | genc)
    #     create client $2
    #     ;;
    d | del | rm)
        del "$2"
        ;;
    dd | ddel | fix | fix-all)
        case $1 in
        fix)
            [[ $2 ]] && {
                change "$2" full
            } || {
                is_change_id=full && change
            }
            return
            ;;
        fix-all)
            shared_config_lock || { err "${shared_config_error:-无法获取公共配置锁}"; return 1; }
            fix_all_locked=1
            is_dont_auto_exit=1
            msg
            shopt -s nullglob
            for is_json_file in "$is_conf_dir"/*.json; do
                v=${is_json_file##*/}
                [[ $v =~ dynamic-port-.*-link ]] && continue
                [[ $v == relay-*.json ]] && continue
                msg "fix: $v"
                change "$v" full
            done
            shopt -u nullglob
            _green "\nfix 完成.\n"
            ;;
        *)
            is_dont_auto_exit=1
            if [[ ! $2 ]]; then
                is_dont_auto_exit=
                err "无法找到需要删除的参数"
                return 1
            fi
            local del_ok=0
            for v in "${@:2}"; do
                if del "$v"; then
                    del_ok=1
                fi
            done
            if ((del_ok == 0)); then
                is_dont_auto_exit=
                return 1
            fi
            ;;
        esac
        is_dont_auto_exit=
        if [[ $fix_all_locked ]]; then
            shared_config_unlock
        fi
        manage_restart_checked "" "配置操作已保存" || return 1
        if [[ $is_del_host ]]; then
            manage_restart_checked caddy "Caddy 配置已更新" || return 1
        fi
        return 0
        ;;
    dns)
        load dns.sh
        dns_set "${@:2}"
        ;;
    debug)
        is_debug=1
        get info "$2"
        warn "如果需要复制; 请把 *uuid, *password, *host, *key 的值改写, 以避免泄露."
        ;;
    fix-config.json)
        block_cn_clean_all_legacy_inbounds "$is_conf_dir"
        rebuild_runtime_config
        ;;
    __post-update)
        migrate_runtime_config || { err "更新后配置迁移失败: ${runtime_sync_error:-未知错误}"; return 1; }
        ;;
    fix-caddyfile)
        if [[ $is_caddy ]]; then
            load caddy.sh
            shared_config_lock || { err "${shared_config_error:-无法获取公共配置锁}"; return 1; }
            if ! caddy_tx_begin; then
                shared_config_unlock
                err "无法备份 Caddy 配置."
                return 1
            fi
            if ! caddy_config new || ! caddy_sync_all_sites; then
                caddy_tx_restore
                caddy_tx_cleanup
                shared_config_unlock
                err "Caddyfile 更新失败，已恢复原配置."
                return 1
            fi
            caddy_apply_restart "Caddyfile 已更新" || {
                shared_config_unlock
                return 1
            }
            shared_config_unlock
            _green "\nfix 完成.\n"
        else
            err "无法执行此操作"
            return 1
        fi
        ;;
    i | info)
        info "$2"
        ;;
    ip)
        get_ip
        msg "$ip"
        ;;
    log)
        load log.sh
        log_set "${@:2}"
        ;;
    url | qr)
        url_qr "$@"
        ;;
    un | uninstall)
        uninstall
        ;;
    u | up | update | U | update.sh)
        is_update_name=$2
        is_update_ver=$3
        [[ ! $is_update_name ]] && is_update_name=core
        [[ $1 == 'U' || $1 == 'update.sh' ]] && {
            is_update_name=sh
            is_update_ver=
        }
        update "$is_update_name" ${is_update_ver:+"$is_update_ver"}
        ;;
    ssss | ss2022)
        get "$@"
        ;;
    s | status)
        [[ ${is_core_ver:-} ]] || init_core_ver
        core_status_read
        msg "\n$is_core_name $is_core_ver: $is_core_status\n"
        if [[ $is_caddy ]]; then
            msg "Caddy $is_caddy_ver: $is_caddy_status\n"
        fi
        ;;
    start | stop | r | restart)
        [[ $2 && $2 != 'caddy' ]] && { err "无法识别 ($2), 请使用: $is_core $1 [caddy]"; return 1; }
        service_action_result "$1" "$2"
        ;;
    reinstall)
        reinstall_script
        ;;
    get-port)
        get_port
        msg "$tmp_port"
        ;;
    main)
        is_main_menu
        ;;
    v | ver | version)
        [[ ${is_core_ver:-} ]] || init_core_ver
        [[ $is_caddy_ver ]] && is_caddy_ver="/ $(_blue Caddy "$is_caddy_ver")"
        msg "\n$(_green "$is_core_name" "$is_core_ver") / $(_cyan "$is_script_name" script "$is_sh_ver") $is_caddy_ver\n"
        ;;
    h | help | --help)
        load help.sh
        show_help "${@:2}"
        ;;
    relay)
        relay_main "${@:2}"
        ;;
    sni-check)
        sni_check_cli "${@:2}"
        ;;
    *)
        is_change_id=
        is_try_change=1
        change test "$1"
        if [[ $is_change_id ]]; then
            unset is_try_change
            [[ $2 ]] && {
                change "$2" "$1" "${@:3}"
            } || {
                change
            }
        else
            err "无法识别 ($1), 获取帮助请使用: $is_core help"
            return 1
        fi
        ;;
    esac
}
