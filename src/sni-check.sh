# REALITY SNI mainland probe checks and read-only health-check entrypoints.

_sni_globalping_timeout=${_sni_globalping_timeout:-8}
_sni_globalping_poll_timeout=${_sni_globalping_poll_timeout:-5}
_sni_globalping_poll_retries=${_sni_globalping_poll_retries:-8}
_sni_globalping_poll_interval=${_sni_globalping_poll_interval:-1}
_sni_ip_country_timeout=${_sni_ip_country_timeout:-8}

# Run a Globalping HTTPS HEAD measurement from a mainland China probe and
# return the finished measurement JSON. Any API, timeout, rate-limit, or
# malformed-response failure returns 1 so callers can degrade gracefully.
sni_globalping_measure_cn() {
    local domain=$1 body response id attempt
    [[ $domain ]] || return 1
    body=$(jq -cn --arg target "$domain" \
        '{type:"http", target:$target, locations:[{country:"CN"}], measurementOptions:{protocol:"HTTPS", request:{method:"HEAD"}}}' 2>/dev/null) || return 1
    response=$(sni_http_post_json 'https://api.globalping.io/v1/measurements' "$_sni_globalping_timeout" "$body") || response=
    id=$(jq -r 'if type == "object" and (.id | type == "string") then .id else empty end' <<<"$response" 2>/dev/null) || id=
    [[ $id =~ ^[A-Za-z0-9_-]+$ ]] || return 1
    for ((attempt = 0; attempt < _sni_globalping_poll_retries; attempt++)); do
        response=$(sni_http_get "https://api.globalping.io/v1/measurements/$id" "$_sni_globalping_poll_timeout") || response=
        [[ $response ]] || return 1
        if jq -e 'type == "object" and .status == "finished"' >/dev/null 2>&1 <<<"$response"; then
            printf '%s\n' "$response"
            return 0
        fi
        sleep "$_sni_globalping_poll_interval"
    done
    return 1
}

_sni_check_line() {
    local index=$1 label=$2 status=$3 detail=${4:-}
    if [[ $detail ]]; then
        printf '  [%s/4] %s: %s（%s）\n' "$index" "$label" "$status" "$detail"
    else
        printf '  [%s/4] %s: %s\n' "$index" "$label" "$status"
    fi
}

# Read-only SNI quad health check. Returns 0 only when every executed check
# passes without risk warnings; public-probe failures degrade to a skip note.
sni_quad_check() {
    local domain=$1
    local tls_detail tls_state rtt edge_state edge_platform measurement results_count probe_status status_code resolved_ip country risk
    local degraded=0
    local -a risks=()

    printf '\nSNI 四重体检: %s\n' "$domain"

    tls_detail=$(sni_probe_tls13_h2_detail "$domain") || tls_detail=
    tls_state=${tls_detail%% *}
    rtt=
    if [[ $tls_detail == 'ok '* ]]; then
        rtt=${tls_detail#ok }
    fi
    case $tls_state in
    ok)
        _sni_check_line 1 'TLSv1.3 + HTTP/2 (ALPN h2)' '通过' "握手 ${rtt} ms"
        ;;
    h2-fail)
        _sni_check_line 1 'TLSv1.3 + HTTP/2 (ALPN h2)' '告警' 'TLSv1.3 通过，但 ALPN 未协商 h2'
        risks+=('ALPN 未协商 h2')
        ;;
    *)
        _sni_check_line 1 'TLSv1.3 + HTTP/2 (ALPN h2)' '告警' 'TLSv1.3 握手失败，无法验证 HTTP/2'
        risks+=('TLSv1.3 握手失败')
        ;;
    esac

    edge_state=$(sni_probe_edge_detail "$domain") || edge_state=
    case $edge_state in
    ok)
        _sni_check_line 2 '非公共 CDN / 云边缘' '通过'
        ;;
    edge\ *)
        edge_platform=${edge_state#edge }
        _sni_check_line 2 '非公共 CDN / 云边缘' '告警' "发现 $edge_platform 响应头"
        risks+=("公共 CDN / 云边缘: $edge_platform")
        ;;
    *)
        _sni_check_line 2 '非公共 CDN / 云边缘' '告警' 'HEAD 请求失败或无有效响应'
        risks+=('非公共 CDN / 云边缘 核验失败')
        ;;
    esac

    measurement=
    results_count=0
    resolved_ip=
    if measurement=$(sni_globalping_measure_cn "$domain"); then
        results_count=$(jq -r 'if (.results | type) == "array" then (.results | length) else 0 end' <<<"$measurement" 2>/dev/null) || results_count=0
        if [[ ! $results_count =~ ^[0-9]+$ ]] || ((results_count == 0)); then
            _sni_check_line 3 '中国大陆直连可达性' '国内探针暂跳过' '无可用大陆探针结果'
            degraded=1
        else
            probe_status=$(jq -r '.results[0].result.status // empty' <<<"$measurement" 2>/dev/null) || probe_status=
            status_code=$(jq -r '.results[0].result.statusCode // empty' <<<"$measurement" 2>/dev/null) || status_code=
            resolved_ip=$(jq -r '.results[0].result.resolvedAddress // empty' <<<"$measurement" 2>/dev/null) || resolved_ip=
            if [[ ! $resolved_ip =~ ^[0-9A-Fa-f:.]+$ ]]; then
                resolved_ip=
            fi
            if [[ $probe_status == finished && $status_code =~ ^[0-9]+$ ]]; then
                _sni_check_line 3 '中国大陆直连可达性' '通过' "HTTP $status_code"
            else
                _sni_check_line 3 '中国大陆直连可达性' '告警' '大陆探针无法建立 HTTPS 连接'
                risks+=('中国大陆不可直连')
            fi
        fi
    else
        _sni_check_line 3 '中国大陆直连可达性' '国内探针暂跳过' 'Globalping 请求失败、超时或限流'
        degraded=1
    fi

    if [[ ! $resolved_ip ]]; then
        _sni_check_line 4 '无中国境内 CDN' '国内探针暂跳过' '未获取到大陆探针解析 IP'
        degraded=1
    else
        country=$(sni_http_get "https://ipinfo.io/$resolved_ip/country" "$_sni_ip_country_timeout") || country=
        country=${country//[$'\r\n\t ']/}
        if [[ ! $country =~ ^[A-Za-z]{2}$ ]]; then
            _sni_check_line 4 '无中国境内 CDN' '国内探针暂跳过' "IP $resolved_ip 归属查询失败"
            degraded=1
        elif [[ ${country^^} == CN ]]; then
            _sni_check_line 4 '无中国境内 CDN' '告警' "解析 IP $resolved_ip 归属 CN，存在中国境内 CDN，强烈建议更换"
            risks+=('中国境内 CDN')
        else
            _sni_check_line 4 '无中国境内 CDN' '通过' "解析 IP $resolved_ip 归属 ${country^^}"
        fi
    fi

    printf '\n'
    if ((${#risks[@]})); then
        printf '体检结论: 存在 %s 项风险，不建议作为 REALITY SNI\n' "${#risks[@]}"
        for risk in "${risks[@]}"; do
            printf '  - %s\n' "$risk"
        done
        return 1
    fi
    if ((degraded)); then
        printf '体检结论: 本地校验通过（国内探针暂跳过），可作为 REALITY SNI\n'
    else
        printf '体检结论: 通过，可作为 REALITY SNI\n'
    fi
    printf 'SNI 建议: %s\n' "$domain"
    return 0
}
# Detect server region and run grouped SNI local fast screening into
# `_sni_rank_domains`, `_sni_rank_rtts`, and `_sni_rank_groups`.
_sni_prepare_ranked_candidates() {
    local region
    region=$(sni_location_region) || region=global
    [[ $region ]] || region=global
    msg "当前地区: $region"
    msg '正在并发执行 SNI 本地快筛...'
    sni_speedtest_rank_groups "$region"
}

_sni_prepare_ranked_for_check() {
    _sni_prepare_ranked_candidates
    if ((${#_sni_rank_domains[@]} == 0)); then
        msg '\n候选池测速全部未命中：当前地区本土池与全球兜底池均无通过 SNI 本地快筛的域名。'
        return 1
    fi
    sni_render_ranked_candidates
}

# Non-TTY no-argument flow: rank the pools, then quad-check the lowest-RTT
# candidate without ever waiting for input.
sni_check_auto() {
    local domain
    _sni_prepare_ranked_for_check || return 1
    domain=${_sni_rank_domains[0]}
    msg "\n自动选择延迟最低的候选: $domain（${_sni_rank_rtts[0]} ms）"
    sni_quad_check "$domain"
}

# TTY no-argument flow: show the grouped ranking, then quad-check the chosen
# number, the default #1, or any custom domain until 0 exits.
sni_check_interactive() {
    local choice domain
    _sni_prepare_ranked_for_check || return 1
    while :; do
        printf '\n请输入编号（回车默认 1），或直接输入自定义域名（0 退出）: '
        form_read -r choice || return 1
        case $choice in
        '') choice=1 ;;
        0) return 0 ;;
        esac
        if [[ $choice =~ ^[1-9][0-9]*$ ]]; then
            if ((10#$choice > ${#_sni_rank_domains[@]})); then
                warn "编号超出范围，请输入 1-${#_sni_rank_domains[@]}"
                continue
            fi
            domain=${_sni_rank_domains[10#$choice - 1]}
        else
            domain=$(sni_sanitize_domain "$choice")
            sni_validate_domain "$domain" || continue
        fi
        sni_quad_check "$domain" || :
    done
}
# Read-only `sb sni-check [domain]` entrypoint. Without a domain it ranks the
# pools on a TTY and quad-checks #1 automatically when stdin is not a TTY.
sni_check_cli() {
    local raw=${1:-} domain
    if [[ ! $raw ]]; then
        if [[ -t 0 ]]; then
            sni_check_interactive
        else
            sni_check_auto
        fi
        return
    fi
    domain=$(sni_sanitize_domain "$raw")
    sni_validate_domain "$domain" || return 1
    sni_quad_check "$domain"
}
