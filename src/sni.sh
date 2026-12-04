# REALITY SNI location lookup, regional candidate pools, and local fast screening.

_sni_location_timeout=10
_sni_probe_timeout=8
_sni_head_timeout=8
_sni_probe_concurrency=4

# Run a network command without inheriting any proxy configuration.
_sni_no_proxy() {
    env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY -u all_proxy -u ALL_PROXY "$@"
}

_sni_now_ms() {
    local now digits
    now=${EPOCHREALTIME:-}
    if [[ $now ]]; then
        digits=${now//[!0-9]/}
        if [[ $digits ]]; then
            printf '%s\n' "$((10#$digits / 1000))"
            return 0
        fi
    fi
    if now=$(date +%s%3N 2>/dev/null) && [[ $now =~ ^[0-9]+$ ]]; then
        printf '%s\n' "$now"
    else
        printf '%s000\n' "$(date +%s)"
    fi
}

# GET with an explicit timeout and a clean proxy environment.
sni_http_get() {
    local url=$1 timeout_secs=$2
    _sni_no_proxy timeout "$timeout_secs" wget --no-check-certificate -q -O - -T "$timeout_secs" -t 1 "$url" 2>/dev/null
}

# Keep declaration order while removing duplicates.
sni_dedup_pool() {
    local -a seen=()
    local item existing found
    for item in "$@"; do
        [[ $item ]] || continue
        found=0
        for existing in "${seen[@]}"; do
            if [[ $existing == "$item" ]]; then
                found=1
                break
            fi
        done
        if ((found)); then
            continue
        fi
        seen+=("$item")
        printf '%s\n' "$item"
    done
}

sni_region_for_country() {
    local country=${1^^} city=${2:-}
    case $country in
    US)
        case $city in
        'San Jose') printf 'us-san-jose\n' ;;
        'Los Angeles') printf 'us-los-angeles\n' ;;
        *) printf 'us\n' ;;
        esac
        ;;
    CA) printf 'ca\n' ;;
    JP) printf 'jp\n' ;;
    HK) printf 'hk\n' ;;
    SG) printf 'sg\n' ;;
    TW) printf 'tw\n' ;;
    KR) printf 'kr\n' ;;
    GB | UK) printf 'gb\n' ;;
    DE) printf 'de\n' ;;
    AT | BE | BG | CH | CY | CZ | DK | EE | ES | FI | FR | GR | HR | HU | IE | IS | IT | LI | LT | LU | LV | MT | NL | NO | PL | PT | RO | SE | SI | SK)
        printf 'eu\n'
        ;;
    *) printf 'global\n' ;;
    esac
}

# Primary source: IPPure (country + US city). Fallback: ipinfo.io country.
sni_location_region() {
    local response country city
    response=$(sni_http_get 'https://my.ippure.com/v1/info' "$_sni_location_timeout") || response=
    if [[ $response ]]; then
        country=$(jq -r 'if type == "object" and (.countryCode | type == "string") then .countryCode else empty end' <<<"$response" 2>/dev/null) || country=
        country=${country//[$'\r\n\t ']/}
        if [[ $country =~ ^[A-Za-z]{2}$ ]]; then
            city=$(jq -r 'if type == "object" and (.city | type == "string") then .city else empty end' <<<"$response" 2>/dev/null) || city=
            sni_region_for_country "$country" "$city"
            return 0
        fi
    fi
    response=$(sni_http_get 'https://ipinfo.io/country' "$_sni_location_timeout") || response=
    country=${response//[$'\r\n\t ']/}
    [[ $country =~ ^[A-Za-z]{2}$ ]] || country=global
    sni_region_for_country "$country" ''
}

# Regional pools. US city pools include the US national pool; DE includes EU.
_sni_pool_us=(www.cdc.gov www.stanford.edu www.usps.com www.nasa.gov www.noaa.gov)
_sni_pool_us_san_jose=(www.sccoe.org historysanjose.org www.rosicrucianpark.org "${_sni_pool_us[@]}")
_sni_pool_us_los_angeles=(lamag.org "${_sni_pool_us[@]}")
_sni_pool_ca=(www.utoronto.ca www.ubc.ca www.mcgill.ca www.uwaterloo.ca www.queensu.ca)
_sni_pool_jp=(www.u-tokyo.ac.jp www.kyoto-u.ac.jp www.osaka-u.ac.jp www.tohoku.ac.jp www.nagoya-u.ac.jp)
_sni_pool_hk=(www.hkapa.edu www.hsu.edu.hk www.hko.gov.hk www.archsd.gov.hk www.hku.hk www.cuhk.edu.hk www.polyu.edu.hk www.cityu.edu.hk)
_sni_pool_sg=(trinitycollege.edu.sg www.nus.edu.sg www.ntu.edu.sg www.smu.edu.sg www.sutd.edu.sg)
_sni_pool_tw=(www.ntu.edu.tw www.nthu.edu.tw www.nycu.edu.tw www.sinica.edu.tw www.ncku.edu.tw)
_sni_pool_kr=(www.snu.ac.kr www.kaist.ac.kr www.yonsei.ac.kr www.korea.ac.kr www.postech.ac.kr)
_sni_pool_gb=(www.ox.ac.uk www.cam.ac.uk www.imperial.ac.uk www.ucl.ac.uk www.ed.ac.uk)
_sni_pool_de=(www.uni-frankfurt.de www.staedelmuseum.de liebieghaus.de www.schirn.de dff.film)
_sni_pool_eu=(www.uva.nl www.kuleuven.be www.polimi.it www.upf.edu www.ethz.ch www.univie.ac.at www.helsinki.fi www.ku.dk www.uio.no www.uw.edu.pl)
_sni_pool_de_merged=("${_sni_pool_de[@]}" "${_sni_pool_eu[@]}")
_sni_pool_global=(www.amd.com www.ibm.com www.ebay.com www.tesla.com www.amazon.com)

sni_pool_for_region() {
    local -a pool
    case $1 in
    us-san-jose) pool=("${_sni_pool_us_san_jose[@]}") ;;
    us-los-angeles) pool=("${_sni_pool_us_los_angeles[@]}") ;;
    us) pool=("${_sni_pool_us[@]}") ;;
    ca) pool=("${_sni_pool_ca[@]}") ;;
    jp) pool=("${_sni_pool_jp[@]}") ;;
    hk) pool=("${_sni_pool_hk[@]}") ;;
    sg) pool=("${_sni_pool_sg[@]}") ;;
    tw) pool=("${_sni_pool_tw[@]}") ;;
    kr) pool=("${_sni_pool_kr[@]}") ;;
    gb) pool=("${_sni_pool_gb[@]}") ;;
    de) pool=("${_sni_pool_de_merged[@]}") ;;
    eu) pool=("${_sni_pool_eu[@]}") ;;
    *) pool=("${_sni_pool_global[@]}") ;;
    esac
    sni_dedup_pool "${pool[@]}"
}

sni_global_pool() {
    printf '%s\n' "${_sni_pool_global[@]}"
}

# Region pool followed by the overseas non-Cloudflare global fallback pool.
sni_static_pool() {
    local -a local_pool=() global_pool=() pool=()
    mapfile -t local_pool < <(sni_pool_for_region "${1:-global}")
    mapfile -t global_pool < <(sni_global_pool)
    pool=("${local_pool[@]}" "${global_pool[@]}")
    sni_dedup_pool "${pool[@]}"
}

sni_pick_random() {
    local -a pool=("$@")
    local max index
    max=$((${#pool[@]} - 1))
    if ((max < 0)); then
        return 1
    fi
    index=$(shuf -i "0-$max" -n1 2>/dev/null) || index=
    if [[ ! $index =~ ^[0-9]+$ ]] || ((index > max)); then
        index=0
    fi
    printf '%s\n' "${pool[index]}"
}

# TLS 1.3 + ALPN h2 handshake, printing the measured handshake RTT in ms.
# Covers both classic and -brief style protocol lines used across OpenSSL versions.
sni_probe_tls13_h2() {
    local host=$1 start end output
    [[ $host ]] || return 1
    start=$(_sni_now_ms)
    output=$(_sni_no_proxy timeout "$_sni_probe_timeout" openssl s_client \
        -connect "$host:443" -servername "$host" -alpn h2 -tls1_3 </dev/null 2>/dev/null) || return 1
    end=$(_sni_now_ms)
    [[ $output =~ Protocol([[:space:]]+version)?[[:space:]]*:?[[:space:]]*TLSv1\.3 ]] || return 1
    [[ ${output,,} =~ alpn[[:space:]]+protocol:[[:space:]]*h2 ]] || return 1
    printf '%s\n' "$((end - start))"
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

# Non-redirect HEAD probe; reject Cloudflare edge headers.
sni_probe_non_cf() {
    local host=$1 headers url
    local -a opts=(--no-check-certificate -q -S --spider -T "$_sni_head_timeout" -t 1)
    [[ $host ]] || return 1
    sni_wget_detect_max_redirect
    if [[ $_sni_wget_max_redirect == 1 ]]; then
        opts+=(--max-redirect=0)
    fi
    url="https://$host/"
    headers=$(_sni_no_proxy timeout "$_sni_head_timeout" wget "${opts[@]}" "$url" 2>&1 >/dev/null) || :
    [[ ${headers,,} == *'http/'* ]] || return 1
    if [[ ${headers,,} == *'cf-ray:'* ]]; then
        return 1
    fi
    if [[ ${headers,,} =~ server:[[:space:]]*cloudflare ]]; then
        return 1
    fi
    return 0
}

# Full local fast screen for one candidate; prints its RTT when qualified.
sni_local_fast_screen() {
    local host=$1 rtt
    [[ $host ]] || return 1
    rtt=$(sni_probe_tls13_h2 "$host") || return 1
    sni_probe_non_cf "$host" || return 1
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
    done < <(sni_fast_screen_pool "${local_pool[@]}")
    if [[ $region != global ]]; then
        mapfile -t global_pool < <(sni_global_pool)
        while IFS=' ' read -r rtt host; do
            if [[ $host ]]; then
                printf '%s\n' "$host"
                return 0
            fi
        done < <(sni_fast_screen_pool "${global_pool[@]}")
    fi
    mapfile -t static_pool < <(sni_static_pool "$region")
    sni_pick_random "${static_pool[@]}"
}
