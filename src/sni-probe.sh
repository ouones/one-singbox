# REALITY SNI local probe adapters and fast screening.

_sni_probe_timeout=${_sni_probe_timeout:-8}
_sni_head_timeout=${_sni_head_timeout:-8}
_sni_probe_concurrency=${_sni_probe_concurrency:-4}

# TLS 1.3 + ALPN h2 handshake detail.
# Prints "ok <rtt_ms>", "tls13-fail", or "h2-fail" so callers can report the
# exact failure stage. Covers classic and -brief style OpenSSL protocol lines as
# well as the "New, TLSv1.3, Cipher is ..." / "Reused, TLSv1.3, ..." handshake
# summary lines that OpenSSL 3.0.x prints when stdin hits EOF before the
# post-handshake NewSessionTicket, which suppresses the whole SSL-Session block.
_sni_openssl_tls13_h2() {
    local host=$1
    set -o pipefail
    _sni_no_proxy timeout "$_sni_probe_timeout" openssl s_client \
        -connect "$host:443" -servername "$host" -alpn h2 -tls1_3 </dev/null 2>/dev/null | tr -d '\0'
}

sni_probe_tls13_h2_detail() {
    local host=$1 start end output nl=$'\n'
    [[ $host ]] || return 1
    start=$(_sni_now_ms)
    if ! output=$(_sni_openssl_tls13_h2 "$host"); then
        printf 'tls13-fail\n'
        return 0
    fi
    end=$(_sni_now_ms)
    [[ $output =~ Protocol([[:space:]]+version)?[[:space:]]*:?[[:space:]]*TLSv1\.3 ||
        $output =~ (^|$nl)(New|Reused),[[:space:]]*TLSv1\.3, ]] || {
        printf 'tls13-fail\n'
        return 0
    }
    [[ ${output,,} =~ alpn[[:space:]]+protocol:[[:space:]]*h2 ]] || {
        printf 'h2-fail\n'
        return 0
    }
    printf 'ok %s\n' "$((end - start))"
}

# TLS 1.3 + ALPN h2 handshake, printing the measured handshake RTT in ms.
sni_probe_tls13_h2() {
    local host=$1 detail rtt
    detail=$(sni_probe_tls13_h2_detail "$host") || return 1
    [[ $detail == 'ok '* ]] || return 1
    rtt=${detail#ok }
    printf '%s\n' "$rtt"
}

sni_wget_detect_max_redirect() {
    if [[ ! ${_sni_wget_max_redirect:-} ]]; then
        if _sni_no_proxy wget --help 2>&1 | grep -q -- '--max-redirect'; then
            _sni_wget_max_redirect=1
        else
            _sni_wget_max_redirect=0
        fi
    fi
}

# Identify a known public CDN / cloud edge platform from lowercased HEAD
# response headers. Prints the platform name, or nothing for ordinary origins.
sni_edge_platform_from_headers() {
    local headers=${1,,} line
    while IFS= read -r line; do
        line=${line%$'\r'}
        if [[ $line =~ ^[[:space:]]*cf-ray: ]] ||
            [[ $line =~ ^[[:space:]]*server:[[:space:]]*cloudflare ]]; then
            printf 'Cloudflare\n'
            return 0
        fi
        if [[ $line =~ ^[[:space:]]*x-amz-cf-(id|pop): ]] ||
            { [[ $line =~ ^[[:space:]]*(via|x-cache|server): ]] && [[ $line == *cloudfront* ]]; }; then
            printf 'AWS CloudFront\n'
            return 0
        fi
        if [[ $line =~ ^[[:space:]]*server:[[:space:]]*amazons3 ]] ||
            [[ $line =~ ^[[:space:]]*x-amz-(request-id|id-2): ]] ||
            [[ $line =~ ^[[:space:]]*x-amzn-(requestid|trace-id): ]]; then
            printf 'AWS 边缘托管\n'
            return 0
        fi
        if [[ $line =~ ^[[:space:]]*x-fastly-request-id: ]] ||
            [[ $line =~ ^[[:space:]]*fastly-restarts: ]] ||
            [[ $line =~ ^[[:space:]]*x-served-by:.*cache- ]]; then
            printf 'Fastly\n'
            return 0
        fi
        if [[ $line =~ ^[[:space:]]*server:[[:space:]]*akamaighost ]] ||
            [[ $line =~ ^[[:space:]]*x-akamai-transformed: ]] ||
            [[ $line =~ ^[[:space:]]*akamai-grn: ]] ||
            [[ $line =~ ^[[:space:]]*x-akamai-request-id: ]]; then
            printf 'Akamai\n'
            return 0
        fi
        if [[ $line =~ ^[[:space:]]*x-(azure-ref|msedge-ref|fd-healthprobe): ]]; then
            printf 'Azure Front Door/Edge\n'
            return 0
        fi
        if [[ $line =~ ^[[:space:]]*via:.*google ]] ||
            [[ $line =~ ^[[:space:]]*server:[[:space:]]*(gws|gfe|sffe|esf)([[:space:]/]|$) ]]; then
            printf 'Google Cloud CDN/GFE\n'
            return 0
        fi
        if [[ $line =~ ^[[:space:]]*server:[[:space:]]*sucuri ]] ||
            [[ $line =~ ^[[:space:]]*x-sucuri-id: ]]; then
            printf 'Sucuri\n'
            return 0
        fi
        if [[ $line =~ ^[[:space:]]*x-iinfo: ]] ||
            [[ $line =~ ^[[:space:]]*x-cdn:.*(imperva|incapsula) ]]; then
            printf 'Imperva/Incapsula\n'
            return 0
        fi
        if [[ $line =~ ^[[:space:]]*server:[[:space:]]*netlify ]] ||
            [[ $line =~ ^[[:space:]]*x-nf-request-id: ]]; then
            printf 'Netlify\n'
            return 0
        fi
        if [[ $line =~ ^[[:space:]]*server:[[:space:]]*vercel ]] ||
            [[ $line =~ ^[[:space:]]*x-vercel-id: ]]; then
            printf 'Vercel\n'
            return 0
        fi
        if [[ $line =~ ^[[:space:]]*server:[[:space:]]*bunnycdn ]]; then
            printf 'BunnyCDN\n'
            return 0
        fi
    done <<<"$headers"
    return 0
}

# Non-redirect HEAD probe detail.
# Prints "ok", "edge <platform>", or "head-fail".
_sni_wget_head() {
    local host=$1
    shift
    _sni_no_proxy timeout "$_sni_head_timeout" wget "$@" "https://$host/" 2>&1 >/dev/null
}

sni_probe_edge_detail() {
    local host=$1 headers platform
    local -a opts=(--no-check-certificate -q -S --spider -T "$_sni_head_timeout" -t 1)
    [[ $host ]] || return 1
    sni_wget_detect_max_redirect
    if [[ $_sni_wget_max_redirect == 1 ]]; then
        opts+=(--max-redirect=0)
    fi
    headers=$(_sni_wget_head "$host" "${opts[@]}") || :
    if [[ ${headers,,} != *'http/'* ]]; then
        printf 'head-fail\n'
        return 0
    fi
    platform=$(sni_edge_platform_from_headers "$headers")
    if [[ $platform ]]; then
        printf 'edge %s\n' "$platform"
        return 0
    fi
    printf 'ok\n'
}

# Non-redirect HEAD probe; reject public CDN / cloud edge responses.
sni_probe_edge() {
    local host=$1 state
    state=$(sni_probe_edge_detail "$host") || return 1
    [[ $state == ok ]]
}

# Full local fast screen for one candidate; prints its RTT when qualified.
sni_local_fast_screen() {
    local host=$1 rtt
    [[ $host ]] || return 1
    rtt=$(sni_probe_tls13_h2 "$host") || return 1
    sni_probe_edge "$host" || return 1
    printf '%s\n' "$rtt"
}

_sni_probe_batch() {
    local result_dir=$1
    shift
    local host result_file pid
    local -a pids=()
    for host in "$@"; do
        (
            local rtt
            rtt=$(sni_local_fast_screen "$host") || exit 0
            result_file=$(mktemp "$result_dir/result.XXXXXX") || exit 0
            printf '%s %s\n' "$rtt" "$host" >"$result_file"
        ) &
        pids+=("$!")
    done
    for pid in "${pids[@]}"; do
        wait "$pid" || :
    done
}

# Screen candidates with bounded concurrency, printing "rtt host" sorted by RTT.
sni_fast_screen_pool() {
    local -a candidates=("$@") batch=()
    local host file rtt domain result_dir
    ((${#candidates[@]})) || return 0
    sni_wget_detect_max_redirect
    result_dir=$(mktemp -d "${TMPDIR:-/tmp}/one-singbox-sni.XXXXXX") || return 1
    for host in "${candidates[@]}"; do
        batch+=("$host")
        if ((${#batch[@]} >= _sni_probe_concurrency)); then
            _sni_probe_batch "$result_dir" "${batch[@]}"
            batch=()
        fi
    done
    if ((${#batch[@]})); then
        _sni_probe_batch "$result_dir" "${batch[@]}"
    fi
    for file in "$result_dir"/*; do
        [[ -f $file ]] || continue
        IFS=' ' read -r rtt domain <"$file" || continue
        if [[ $domain ]]; then
            printf '%s %s\n' "$rtt" "$domain"
        fi
    done | sort -n -k1,1 -k2,2
    rm -rf "$result_dir"
}
