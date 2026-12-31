# Node probing, validation, Reality/Snell helpers, and share/QR rendering.

node_count() {
    local dir=${is_conf_dir:-/etc/sing-box/conf} file count=0
    (
        shopt -s nullglob
        for file in "$dir"/*.json; do
            [[ ${file##*/} == relay-* || ${file##*/} =~ dynamic-port-.*-link ]] && continue
            count=$((count + 1))
        done
        printf '%s\n' "$count"
    )
}

get_uuid() {
    tmp_uuid=$(cat /proc/sys/kernel/random/uuid)
}

json_strip_comments() {
    awk '
    {
        line = ""
        in_string = 0
        escaped = 0
        for (i = 1; i <= length($0); i++) {
            char = substr($0, i, 1)
            if (in_string) {
                line = line char
                if (escaped) {
                    escaped = 0
                } else if (char == "\\") {
                    escaped = 1
                } else if (char == "\"") {
                    in_string = 0
                }
            } else if (char == "\"") {
                in_string = 1
                line = line char
            } else if (char == "/" && substr($0, i + 1, 1) == "/") {
                break
            } else {
                line = line char
            }
        }
        print line
    }' "$1"
}

# One-line node label for selection lists: name · protocol · :port · outbound (note).
node_list_label() {
    local cfg=$1 json= type= port= transport= tls= reality= proto= outbound= name= base=
    json=$(json_strip_comments "$is_conf_dir/$cfg" 2>/dev/null) || json=
    if [[ $json ]]; then
        IFS=$'\t' read -r type port transport tls reality < <(
            jq -r '[.inbounds[0].type // "", ((.inbounds[0].listen_port // "") | tostring), (.inbounds[0].transport.type // ""), (if .inbounds[0].tls.enabled == true then "tls" else "" end), (if .inbounds[0].tls.reality.enabled == true then "reality" else "" end)] | @tsv' <<<"$json" 2>/dev/null
        ) || true
    fi
    case $type in
    vless)
        if [[ $reality ]]; then
            [[ $transport == http ]] && proto=VLESS-HTTP2-REALITY || proto=VLESS-REALITY
        else
            case $transport in
            ws) proto=VLESS-WS-TLS ;;
            http) proto=VLESS-HTTP2-TLS ;;
            httpupgrade) proto=VLESS-HTTPUpgrade-TLS ;;
            *) proto=VLESS ;;
            esac
        fi
        ;;
    vmess)
        case $transport in
        ws) [[ $tls ]] && proto=VMess-WS-TLS || proto=VMess-WS ;;
        http) [[ $tls ]] && proto=VMess-HTTP2-TLS || proto=VMess-HTTP ;;
        httpupgrade) proto=VMess-HTTPUpgrade-TLS ;;
        quic) proto=VMess-QUIC ;;
        *) proto=VMess-TCP ;;
        esac
        ;;
    trojan)
        case $transport in
        ws) proto=Trojan-WS-TLS ;;
        http) proto=Trojan-HTTP2-TLS ;;
        httpupgrade) proto=Trojan-HTTPUpgrade-TLS ;;
        *) proto=Trojan ;;
        esac
        ;;
    shadowsocks) proto=Shadowsocks ;;
    snell) proto=Snell ;;
    socks) proto=SOCKS5 ;;
    tuic) proto=TUIC ;;
    hysteria2) proto=Hysteria2 ;;
    anytls) proto=AnyTLS ;;
    direct) proto=Direct ;;
    esac
    [[ $proto ]] || { note_format_list_label "$cfg" "$cfg"; return; }
    name=$(node_name_for_link "$cfg")
    [[ $name ]] || name=${cfg%.json}
    outbound=$(current_outbound_mode_display "$cfg")
    [[ $outbound ]] || outbound='IPv4 优先'
    base="$name · $proto"
    [[ $port ]] && base="$base · :$port"
    base="$base · $outbound"
    note_format_list_label "$cfg" "$base"
}

get_snell_psk() {
    local psk
    psk=$(openssl rand -base64 32 2>/dev/null | tr -d '\n') || return 1
    [[ $psk ]] || return 1
    printf '%s\n' "$psk"
}

snell_version_valid() {
    [[ $1 == 5 || $1 == 6 ]]
}

snell_mode_valid() {
    [[ $1 =~ ^(default|unshaped|unsafe-raw)$ ]]
}

snell_mode_desc() {
    echo -e "\n------------- Snell v6 运行模式说明 -------------\n1. default    \e[92m[推荐]\e[0m     : 使用默认的流量处理与填充策略。\n2. unshaped   \e[96m[减少填充]\e[0m : 不使用流量整形和额外填充。\n3. unsafe-raw \e[33m[裸传输]\e[0m   : 不提供流量保护，仅用于可信的内网或专用线路。\n--------------------------------------------------"
}

snell_obfs_mode_valid() {
    [[ $1 == none || $1 == http ]]
}

config_port_used() {
    local wanted=$1 current=${2:-} transport=${3:-both} file nullglob_was_set=0 status=1
    if shopt -q nullglob; then
        nullglob_was_set=1
    fi
    shopt -s nullglob
    for file in "$is_conf_dir"/*.json; do
        [[ ${file##*/} == "$current" ]] && continue
        if jq -e --argjson port "$wanted" --arg transport "$transport" '
            def listens_tcp:
                (.network // "") != "udp" and
                (.transport.type // "") != "quic" and
                (.type != "hysteria" and .type != "hysteria2" and .type != "tuic");
            def listens_udp:
                if .network == "tcp" then false
                elif .network == "udp" then true
                elif (.transport.type // "") == "quic" or .type == "hysteria" or .type == "hysteria2" or .type == "tuic" then true
                elif .type == "vless" or .type == "vmess" or .type == "trojan" or .type == "anytls" or .type == "socks" or .type == "http" or .type == "mixed" or .type == "shadowtls" then false
                else true end;
            any(.inbounds[]?;
                .listen_port == $port and
                (if $transport == "tcp" then listens_tcp
                 elif $transport == "udp" then listens_udp
                 else true end))
        ' "$file" >/dev/null 2>&1; then
            status=0
            break
        fi
    done
    ((nullglob_was_set)) || shopt -u nullglob
    return "$status"
}

snell_config_port_used() {
    config_port_used "$@"
}

validate_snell() {
    local current_port
    require_min_core_version
    [[ $(is_test port "$port") ]] || { err "($port) 不是一个有效的端口. $is_err_tips"; return 1; }
    current_port=$(jq -r '.inbounds[0].listen_port // empty' "$is_conf_dir/${is_config_file:-missing}" 2>/dev/null)
    if [[ $port != "$current_port" ]] && [[ $(is_test port_used "$port") ]]; then
        err "无法使用 ($port) 端口. $is_err_tips"
        return 1
    fi
    config_port_used "$port" "${is_config_file:-}" && { err "无法使用 ($port) 端口. $is_err_tips"; return 1; }
    [[ $snell_psk ]] || { err "Snell PSK 不能为空. $is_err_tips"; return 1; }
    snell_version_valid "$snell_version" || { err "Snell 版本只支持 5 或 6. $is_err_tips"; return 1; }
    if [[ $snell_version == 6 ]]; then
        ((${#snell_psk} >= 12 && ${#snell_psk} <= 255)) || { err "Snell v6 PSK 长度必须在 12 到 255 字符之间. $is_err_tips"; return 1; }
        snell_mode_valid "$snell_mode" || { err "Snell 运行模式只支持 default, unshaped 或 unsafe-raw. $is_err_tips"; return 1; }
    else
        snell_obfs_mode_valid "$snell_obfs_mode" || { err "Snell 混淆模式只支持 none 或 http. $is_err_tips"; return 1; }
    fi
}

get_ip() {
    [[ $ip || $is_no_auto_tls || $is_gen || $is_dont_get_ip ]] && return
    local flag trace line candidate=
    for flag in -4 -6; do
        trace=$(_wget "$flag" -qO- https://one.one.one.one/cdn-cgi/trace 2>/dev/null) || continue
        while IFS= read -r line || [[ -n $line ]]; do
            line=${line%$'\r'}
            [[ $line == ip=* ]] || continue
            candidate=${line#ip=}
            if is_valid_ipv4_addr "$candidate" || is_valid_ipv6_addr "$candidate"; then
                export ip="$candidate"
                return 0
            fi
        done <<<"$trace"
    done
    err "无法获取服务器公网 IP。请检查网络连接后重试。"
    return 1
}

get_port() {
    local is_count=0
    while :; do
        ((is_count++))
        if [[ $is_count -ge 233 ]]; then
            err "已尝试 233 次，仍未找到可用端口。请检查端口占用情况。"
        fi
        tmp_port=$(shuf -i 20000-65535 -n 1)
        [[ ! $(node_port_used "$tmp_port" "$is_new_protocol") && $tmp_port != "$port" ]] && break
    done
}

get_pbk() {
    local pbk_output
    local -a is_tmp_pbk=()
    pbk_output=$("$is_core_bin" generate reality-keypair)
    mapfile -t is_tmp_pbk < <(sed 's/.*:[[:space:]]*//' <<<"$pbk_output")
    is_public_key=${is_tmp_pbk[1]}
    is_private_key=${is_tmp_pbk[0]}
}

is_test() {
    case $1 in
    number)
        if [[ $2 != *$'\n'* && $2 != *$'\r'* ]]; then
            echo "$2" | grep -E '^[1-9][0-9]?+$'
        fi
        ;;
    port)
        if [[ $(is_test number "$2") ]]; then
            [[ $2 -le 65535 ]] && echo ok
        fi
        ;;
    port_used)
        [[ $(node_port_used "$2" "$is_new_protocol") && ! $is_cant_test_port ]] && echo ok
        ;;
    domain)
        if [[ $2 != *$'\n'* && $2 != *$'\r'* ]]; then
            echo "$2" | grep -E -i '^\w(\w|\-|\.)?+\.\w+$'
        fi
        ;;
    path)
        if [[ $2 != *$'\n'* && $2 != *$'\r'* ]]; then
            echo "$2" | grep -E -i '^\/\w(\w|\-|\/)?+\w$'
        fi
        ;;
    uuid)
        if [[ $2 != *$'\n'* && $2 != *$'\r'* ]]; then
            echo "$2" | grep -E -i '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
        fi
        ;;
    esac

}

is_port_used() {
    if [[ $(type -P netstat) ]]; then
        [[ ! $is_used_port ]] && is_used_port="$(netstat -tunlp | sed -n 's/.*:\([0-9]\+\).*/\1/p' | sort -nu)"
        printf '%s\n' "$is_used_port" | tr ' ' '\n' | grep -x -- "$1"
        return
    fi
    if [[ $(type -P ss) ]]; then
        [[ ! $is_used_port ]] && is_used_port="$(ss -tunlp | sed -n 's/.*:\([0-9]\+\).*/\1/p' | sort -nu)"
        printf '%s\n' "$is_used_port" | tr ' ' '\n' | grep -x -- "$1"
        return
    fi
    is_cant_test_port=1
    msg "$is_warn 无法检测端口是否可用."
    msg "请执行: $(_yellow "${cmd} update -y; ${cmd} install net-tools -y") 来修复此问题."
}

node_protocol_transport() {
    case ${1,,} in
    *hysteria* | tuic | *quic*)
        printf 'udp\n'
        ;;
    vless* | vmess | trojan | anytls | socks* | http | mixed | shadowtls)
        printf 'tcp\n'
        ;;
    *)
        printf 'both\n'
        ;;
    esac
}

_is_proto_port_used() {
    local proto=$1 wanted=$2 ss_flag netstat_flag output line state recv send local_address peer process port
    case $proto in
    tcp) ss_flag=-Hlnpt; netstat_flag=-tnlp ;;
    udp) ss_flag=-Hlnpu; netstat_flag=-unlp ;;
    *) return 1 ;;
    esac
    if [[ $(type -P ss) ]]; then
        output=$(ss "$ss_flag" 2>/dev/null) || {
            is_cant_test_port=1
            return 0
        }
        while read -r state recv send local_address peer process; do
            port=${local_address##*:}
            [[ $port == "$wanted" ]] && return 0
        done <<<"$output"
        return 1
    fi
    if [[ $(type -P netstat) ]]; then
        output=$(netstat "$netstat_flag" 2>/dev/null) || {
            is_cant_test_port=1
            return 0
        }
        while read -r line; do
            if [[ $proto == tcp ]]; then
                [[ $line == tcp* && $line == *LISTEN* ]] || continue
            else
                [[ $line == udp* ]] || continue
            fi
            local_address=$(awk '{print $4}' <<<"$line")
            port=${local_address##*:}
            [[ $port == "$wanted" ]] && return 0
        done <<<"$output"
        return 1
    fi
    is_cant_test_port=1
    return 0
}

is_tcp_port_used() {
    _is_proto_port_used tcp "$1"
}

is_udp_port_used() {
    _is_proto_port_used udp "$1"
}

node_port_used() {
    local port=$1 transport
    transport=$(node_protocol_transport "${2:-}")
    case $transport in
    tcp) is_tcp_port_used "$port" && printf '%s\n' "$port" ;;
    udp) is_udp_port_used "$port" && printf '%s\n' "$port" ;;
    *) is_port_used "$port" ;;
    esac
}

footer_msg() {
    [[ $is_core_stop && ! $is_new_json ]] && warn "$is_core_name 当前处于停止状态."
    [[ $is_caddy_stop && $host ]] && warn "Caddy 当前处于停止状态."
    return 0
}

render_qrcode() {
    local url=$1 mode=${2:-auto}
    local terminal_size terminal_rows terminal_columns qr_output qr_width qr_height install_command margin
    local margins=(2) best_width best_height
    [[ $mode == force ]] && margins=(2 1)
    msg "------------- $is_config_name & QR code 二维码 -------------"
    msg
    if [[ $(type -P qrencode) ]]; then
        if ! terminal_size=$(stty size 2>/dev/null) || [[ ! $terminal_size =~ ^[1-9][0-9]*[[:space:]]+[1-9][0-9]*$ ]]; then
            warn "($is_config_name) 无法读取终端尺寸，未显示二维码，请复制上方链接."
            msg
            return 1
        fi
        read -r terminal_rows terminal_columns <<<"$terminal_size"
        for margin in "${margins[@]}"; do
            if ! qr_output=$(qrencode -t UTF8 -m "$margin" "$url"); then
                warn "($is_config_name) QR code 二维码生成失败，请复制上方链接."
                msg
                return 1
            fi
            qr_width=$(printf '%s\n' "$qr_output" | sed -e 's/█/x/g' -e 's/▀/x/g' -e 's/▄/x/g' | wc -L)
            qr_height=$(printf '%s\n' "$qr_output" | wc -l)
            best_width=$qr_width
            best_height=$qr_height
            if ((qr_width < terminal_columns && qr_height < terminal_rows)); then
                if [[ $mode != force ]] && ((qr_width > 48 || qr_height > 24)); then
                    warn "($is_config_name) 二维码较大（${qr_width}x${qr_height}），已收起；输入 sb qr 节点名 查看，或使用下方浏览器二维码链接."
                    msg
                    return 1
                fi
                printf '%s\n' "$qr_output"
                msg
                return 0
            fi
        done
        warn "($is_config_name) 终端空间不足（当前 ${terminal_columns}x${terminal_rows}，二维码需要 ${best_width}x${best_height}），未显示二维码，请使用下方浏览器二维码链接."
        msg
        return 1
    else
        install_command=$(qrcode_dependency_install_command) || install_command=qrencode
        msg "请安装 qrencode: $(_green "$install_command")；当前仍可复制上方链接，也可通过主动更新脚本重试."
    fi
    msg
    return 1
}

show_qrcode_link() {
    local encoded_url
    encoded_url=$(jq -rn --arg uri "$1" '$uri | @uri')
    local link="https://qr.sonnets.cv/#data=${encoded_url}"
    msg "如果无法正常显示或识别, 请使用下面的链接来生成二维码:"
    msg "\n\e[4;${is_color}m${link}\e[0m\n"
}

url_qr() {
    local is_dont_show_info=1
    info "$2"
    if [[ $1 == 'qr' && $is_protocol == snell ]]; then
        err "Snell 不支持二维码生成，请使用 URL 链接或 Surge 配置"
    fi
    if [[ $is_url ]]; then
        if [[ $1 == 'url' ]]; then
            msg "\n------------- $is_config_name & URL 链接 -------------"
            msg "\n\e[${is_color}m${is_url}\e[0m\n"
            if [[ $is_surge_str ]]; then
                msg "------------- Surge 配置 -------------"
                msg "\n\e[${is_color}m${is_surge_str}\e[0m\n"
            fi
            footer_msg
        else
            msg "\n\e[${is_color}m${is_url}\e[0m\n"
            render_qrcode "$is_url" force || :
            show_qrcode_link "$is_url"
            footer_msg
        fi
    else
        [[ $1 == 'url' ]] && {
            err "($is_config_name) 无法生成 URL 链接."
        } || {
            err "($is_config_name) 无法生成 QR code 二维码."
        }
    fi
}
