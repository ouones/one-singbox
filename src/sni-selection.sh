# REALITY SNI candidate selection, ranking, and interactive picking.

_sni_local_sample_size=${_sni_local_sample_size:-10}
_sni_global_sample_size=${_sni_global_sample_size:-4}

# Randomly sample up to `limit` unique items from a pool without external tools.
# limit <= 0 or pool size <= limit returns all items in original order.
sni_sample_pool() {
    local limit=$1
    shift
    local -a pool=("$@")
    local n=${#pool[@]} i j tmp
    if ((n == 0)); then
        return 0
    fi
    if ((limit <= 0 || n <= limit)); then
        printf '%s\n' "${pool[@]}"
        return 0
    fi
    for ((i = 0; i < limit; i++)); do
        j=$((i + RANDOM % (n - i)))
        tmp=${pool[i]}
        pool[i]=${pool[j]}
        pool[j]=$tmp
        printf '%s\n' "${pool[i]}"
    done
}

# Screen a random sample of `limit` candidates first; if none qualify and more
# candidates remain, fall back to screening the remaining unsampled candidates.
_sni_screen_pool_sampled() {
    local limit=$1
    shift
    local -a candidates=("$@") shuffled=() first_batch=() rest_batch=() results=()
    local n=${#candidates[@]} i j tmp
    if ((n == 0)); then
        return 0
    fi
    if ((limit <= 0 || n <= limit)); then
        sni_fast_screen_pool "${candidates[@]}"
        return 0
    fi
    shuffled=("${candidates[@]}")
    for ((i = 0; i < limit; i++)); do
        j=$((i + RANDOM % (n - i)))
        tmp=${shuffled[i]}
        shuffled[i]=${shuffled[j]}
        shuffled[j]=$tmp
    done
    first_batch=("${shuffled[@]:0:limit}")
    rest_batch=("${shuffled[@]:limit}")
    mapfile -t results < <(sni_fast_screen_pool "${first_batch[@]}")
    if ((${#results[@]} > 0)); then
        printf '%s\n' "${results[@]}"
        return 0
    fi
    if ((${#rest_batch[@]} > 0)); then
        sni_fast_screen_pool "${rest_batch[@]}"
    fi
}

# Non-interactive selection: local qualified lowest RTT -> global qualified
# lowest RTT -> static merged pool random fallback.
sni_select_auto() {
    local region rtt host
    local -a local_pool=() global_pool=() static_pool=()
    region=$(sni_location_region) || region=global
    [[ $region ]] || region=global
    mapfile -t local_pool < <(sni_pool_for_region "$region")
    while IFS=' ' read -r rtt host; do
        if [[ $host ]]; then
            printf '%s\n' "$host"
            return 0
        fi
    done < <(_sni_screen_pool_sampled "$_sni_local_sample_size" "${local_pool[@]}")
    if [[ $region != global ]]; then
        mapfile -t global_pool < <(sni_global_pool)
        while IFS=' ' read -r rtt host; do
            if [[ $host ]]; then
                printf '%s\n' "$host"
                return 0
            fi
        done < <(_sni_screen_pool_sampled "$_sni_global_sample_size" "${global_pool[@]}")
    fi
    mapfile -t static_pool < <(sni_static_pool "$region")
    sni_pick_random "${static_pool[@]}"
}

# Screen the detected region's local pool and the overseas fallback pool, then
# store the qualified candidates in display order: local group first, global
# group second, each sorted by handshake RTT ascending.
sni_speedtest_rank_groups() {
    local region=${1:-global} rtt host group
    local -a pool=()
    _sni_rank_region=$region
    _sni_rank_domains=()
    _sni_rank_rtts=()
    _sni_rank_groups=()
    if [[ $region == global ]]; then
        group=global
        mapfile -t pool < <(sni_global_pool)
    else
        group=local
        mapfile -t pool < <(sni_pool_for_region "$region")
    fi
    while IFS=' ' read -r rtt host; do
        [[ $host ]] || continue
        _sni_rank_domains+=("$host")
        _sni_rank_rtts+=("$rtt")
        _sni_rank_groups+=("$group")
    done < <(_sni_screen_pool_sampled "$_sni_local_sample_size" "${pool[@]}")
    if [[ $region != global ]]; then
        mapfile -t pool < <(sni_global_pool)
        while IFS=' ' read -r rtt host; do
            [[ $host ]] || continue
            _sni_rank_domains+=("$host")
            _sni_rank_rtts+=("$rtt")
            _sni_rank_groups+=('global')
        done < <(_sni_screen_pool_sampled "$_sni_global_sample_size" "${pool[@]}")
    fi
}

# Render the ranked candidates grouped by pool with consecutive numbering
# across the whole displayed list.
sni_render_ranked_candidates() {
    local i printed group label
    if ((${#_sni_rank_domains[@]} == 0)); then
        return 1
    fi
    msg "\nSNI 测速排行（SNI 本地快筛，按握手 RTT 升序）:"
    for group in local global; do
        case $group in
        local) label='当前地区本土推荐' ;;
        global) label='全球通用兜底池' ;;
        esac
        printed=0
        for i in "${!_sni_rank_domains[@]}"; do
            [[ ${_sni_rank_groups[i]} == "$group" ]] || continue
            if ((printed == 0)); then
                msg "\n$label:"
                printed=1
            fi
            printf '  %2d) %-44s %s ms\n' "$((i + 1))" "${_sni_rank_domains[i]}" "${_sni_rank_rtts[i]}"
        done
        if ((printed == 0)) && [[ $group == global || ${_sni_rank_region:-} != global ]]; then
            msg "\n$label:"
            printf '  （暂无通过快筛的候选）\n'
        fi
    done
}
# Interactive SNI selection shared by REALITY node creation and SNI changes.
# The result is written to `sni_picked_domain`; return status 2 means the user
# cancelled, and callers must not write any configuration in that case.
sni_picked_domain=

# Read a numbered choice, defaulting to 1 on Enter. Returns 2 for 0/q.
_sni_interactive_read_number() {
    local var=$1 max=$2
    printf '请输入选项编号 [1-%s] (回车默认 1，0 返回上级):' "$max"
    form_read -r "$var" || return 1
    case ${!var} in
    0 | q | Q) return 2 ;;
    '') printf -v "$var" '%s' 1 ;;
    esac
    return 0
}

# Run the quad check and accept the domain, or offer a y/N force-use choice
# when the check reports risks. Returns 2 when the user declines the risks.
sni_interactive_accept() {
    local domain=$1 answer=
    if sni_quad_check "$domain"; then
        sni_picked_domain=$domain
        msg "\n已选择 SNI 域名: $(_green "$domain")"
        return 0
    fi
    msg "\n该域名存在风险，建议重新选择 SNI 域名。"
    printf '仍要强制使用该域名吗？[y/N] (默认 N 返回重新选择):'
    form_read -r answer || return 1
    case $answer in
    y | Y)
        sni_picked_domain=$domain
        msg "\n已强制使用 SNI 域名: $(_green "$domain")"
        return 0
        ;;
    esac
    msg "\n已放弃该域名，请重新选择。"
    return 2
}

sni_interactive_manual() {
    local raw= domain=
    while :; do
        printf '请输入自定义 SNI 域名 (例如 example.com，0 返回上级):'
        form_read -r raw || return 1
        case $raw in
        0 | q | Q)
            msg "\n已返回 SNI 选择。"
            return 2
            ;;
        esac
        domain=$(sni_sanitize_domain "$raw")
        sni_validate_domain "$domain" || continue
        sni_interactive_accept "$domain"
        return $?
    done
}

sni_interactive_auto() {
    local pick= read_status= default_domain=
    _sni_prepare_ranked_candidates

    if ((${#_sni_rank_domains[@]} == 0)); then
        msg "\n本地快筛未找到可用域名（TLSv1.3、ALPN h2 或非公共 CDN / 云边缘校验全部失败）。"
        msg "可以改用默认海外域名，或手动输入自定义域名。"
        default_domain=${_sni_pool_global[0]}
        while :; do
            menu_select parent sni_fallback_choice "\n请选择回退方式:\n" \
                "使用默认海外域名 $default_domain（含四重体检）" \
                "手动输入域名（含四重体检）"
            pick=$?
            [[ $pick == 2 ]] && return 2
            [[ $pick == 0 ]] || return 1
            case $REPLY in
            1)
                sni_interactive_accept "$default_domain"
                pick=$?
                [[ $pick == 2 ]] && continue
                return "$pick"
                ;;
            2)
                sni_interactive_manual
                pick=$?
                [[ $pick == 2 ]] && continue
                return "$pick"
                ;;
            esac
        done
    fi

    sni_render_ranked_candidates

    while :; do
        _sni_interactive_read_number pick "${#_sni_rank_domains[@]}"
        read_status=$?
        [[ $read_status == 2 ]] && {
            msg "\n已返回 SNI 选择。"
            return 2
        }
        [[ $read_status == 0 ]] || return 1
        if [[ $pick =~ ^[0-9]+$ ]] && ((10#$pick >= 1 && 10#$pick <= ${#_sni_rank_domains[@]})); then
            sni_interactive_accept "${_sni_rank_domains[10#$pick - 1]}"
            return $?
        fi
        warn "输入无效，请输入 1-${#_sni_rank_domains[@]} 中的编号。"
    done
}

# Three-option interactive REALITY SNI picker. Sets `sni_picked_domain` on
# success and returns 2 when cancelled (the caller must not write any config).
sni_interactive_pick() {
    local pick_status= previous_default=${is_default_arg-} had_default=
    [[ ${is_default_arg+x} ]] && had_default=1
    sni_picked_domain=
    while :; do
        is_default_arg='自动测速优选（推荐）'
        menu_select parent sni_choice "\n请选择 REALITY SNI 获取方式:\n" \
            '自动测速优选（推荐）' \
            '手动输入域名（含四重体检）' \
            '免测使用默认海外域名'
        pick_status=$?
        if [[ $had_default ]]; then
            is_default_arg=$previous_default
        else
            unset is_default_arg
        fi
        if [[ $pick_status == 2 ]]; then
            msg "\n已取消 SNI 选择，未改动任何配置。"
            return 2
        fi
        [[ $pick_status == 0 ]] || return 1
        case $REPLY in
        1)
            sni_interactive_auto
            pick_status=$?
            ;;
        2)
            sni_interactive_manual
            pick_status=$?
            ;;
        3)
            sni_picked_domain=${_sni_pool_global[0]}
            msg "\n已选择默认海外域名: $(_green "$sni_picked_domain")（未测速、未体检）"
            return 0
            ;;
        *)
            pick_status=1
            ;;
        esac
        [[ $pick_status == 2 ]] && continue
        [[ $pick_status == 0 ]] && return 0
        return 1
    done
}
