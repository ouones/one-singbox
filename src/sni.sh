# REALITY SNI location lookup, regional candidate pools, and local fast screening.

_sni_location_timeout=10
_sni_probe_timeout=8
_sni_head_timeout=8
_sni_probe_concurrency=4
_sni_local_sample_size=${_sni_local_sample_size:-10}
_sni_global_sample_size=${_sni_global_sample_size:-4}
_sni_globalping_timeout=8
_sni_globalping_poll_timeout=5
_sni_globalping_poll_retries=8
_sni_globalping_poll_interval=1
_sni_ip_country_timeout=8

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

# JSON POST with an explicit timeout and a clean proxy environment.
sni_http_post_json() {
    local url=$1 timeout_secs=$2 body=$3
    _sni_no_proxy timeout "$timeout_secs" wget --no-check-certificate -q -O - -T "$timeout_secs" -t 1 \
        --header='Content-Type: application/json' --post-data="$body" "$url" 2>/dev/null
}

# Normalize user input into a bare lowercase domain: trim whitespace, drop
# protocol, path, query, fragment, and port.
sni_sanitize_domain() {
    local raw=${1:-}
    raw=${raw#"${raw%%[![:space:]]*}"}
    raw=${raw%"${raw##*[![:space:]]}"}
    raw=${raw,,}
    case $raw in
    http://*) raw=${raw#http://} ;;
    https://*) raw=${raw#https://} ;;
    esac
    raw=${raw%%[?#]*}
    raw=${raw%%/*}
    if [[ $raw =~ ^(.*):[0-9]+$ ]]; then
        raw=${BASH_REMATCH[1]}
    fi
    printf '%s\n' "$raw"
}

# Validate a sanitized domain; prints the concrete reason and returns 1.
sni_validate_domain() {
    local domain=$1 label reason=
    local -a labels=()
    if [[ ! $domain ]]; then
        reason='域名不能为空'
    elif ((${#domain} > 253)); then
        reason='域名长度超过 253 个字符'
    elif [[ $domain != *.* ]]; then
        reason='缺少点分隔的顶级域名'
    elif [[ $domain == .* || $domain == *. || $domain == *..* ]]; then
        reason='不能以点开头或结尾，也不能包含连续的点'
    elif [[ ! $domain =~ ^[a-z0-9.-]+$ ]]; then
        reason='仅允许小写字母、数字、点和连字符'
    else
        IFS=. read -r -a labels <<<"$domain"
        for label in "${labels[@]}"; do
            if [[ ! $label ]]; then
                reason='不能包含空标签'
                break
            fi
            if ((${#label} > 63)); then
                reason="标签 $label 超过 63 个字符"
                break
            fi
            if [[ $label == -* || $label == *- ]]; then
                reason="标签 $label 不能以连字符开头或结尾"
                break
            fi
            if [[ ! $label =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]]; then
                reason="标签 $label 格式无效"
                break
            fi
        done
    fi
    if [[ $reason ]]; then
        warn "域名格式无效: ${domain:-<空>}（$reason）"
        return 1
    fi
    return 0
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
    NL) printf 'nl\n' ;;
    AT | BE | BG | CH | CY | CZ | DK | EE | ES | FI | FR | GR | HR | HU | IE | IS | IT | LI | LT | LU | LV | MT | NO | PL | PT | RO | SE | SI | SK)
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

# Regional pools. US city pools include the US national pool; DE/NL/GB include EU.
_sni_pool_us=(
    www.ufl.edu www.unr.edu www.washington.edu www.virginia.edu www.nd.edu
    www.bsu.edu www.northeastern.edu www.marshall.edu www.harvard.edu www.temple.edu
    www.uncg.edu www.reed.edu www.slu.edu www.umt.edu www.wwu.edu
    www.sc.edu www.ttu.edu www.bgsu.edu www.iastate.edu www.butler.edu
)
_sni_pool_us_san_jose=(
    historysanjose.org www.vta.org www.chabotcollege.edu www.gavilan.edu www.mpc.edu
    www.4cd.edu www.samuelmerritt.edu www.csueastbay.edu www.losmedanos.edu www.ucmerced.edu
    www.santarosa.edu www.ndnu.edu www.solano.edu www.sjlibrary.org www.evc.edu
    "${_sni_pool_us[@]}"
)
_sni_pool_us_los_angeles=(
    lamag.org www.lmu.edu www.smc.edu www.pasadena.edu www.glendale.edu
    www.mtsac.edu www.csulb.edu www.hmc.edu www.sandiego.edu www.msmu.edu
    www.vvc.edu www.sciarc.edu www.hancockcollege.edu www.rcc.edu www.mvc.edu
    "${_sni_pool_us[@]}"
)
_sni_pool_ca=(
    www.uwo.ca www.uwindsor.ca www.cstj.qc.ca www.cegepst.qc.ca www.douglascollege.ca
    www.parl.ca www.canadorecollege.ca www.torontomu.ca www.nic.bc.ca www.mohawkcollege.ca
    www.fanshawec.ca www.cna.nl.ca www.smu.ca www.algonquincollege.com www.lakelandcollege.ca
)
_sni_pool_jp=(
    www.titech.ac.jp www.nii.ac.jp www.ritsumei.ac.jp www.chuo-u.ac.jp www.tottori-u.ac.jp
    www.ehime-u.ac.jp www.tufs.ac.jp www.kyutech.ac.jp www.chiba-u.ac.jp www.otaru-uc.ac.jp
    www.ynu.ac.jp www.hosei.ac.jp www.u-ryukyu.ac.jp www.akita-u.ac.jp www.hirosaki-u.ac.jp
    www.saitama-u.ac.jp www.aoyama.ac.jp www.oita-u.ac.jp www.kindai.ac.jp www.osaka-u.ac.jp
)
_sni_pool_hk=(
    www.hko.gov.hk www.hkapa.edu www.hkpl.gov.hk www.chuhai.edu.hk www.hkrit.org
    www.gov.hk www.info.gov.hk www.td.gov.hk www.ird.gov.hk www.immd.gov.hk
    www.hkma.gov.hk www.hkex.com.hk www.hkjc.com www.hsu.edu.hk www.mtr.com.hk
)
_sni_pool_sg=(
    trinitycollege.edu.sg www.curtin.edu.sg www.sea.com www.stengg.com www.zoo.com.sg
    www.fairprice.com.sg www.lsbf.edu.sg www.lazada.sg www.rwsentosa.com www.safra.sg
    www.turfclub.com.sg www.lia.org.sg www.sccci.org.sg www.sma.org.sg www.greateasternlife.com
)
_sni_pool_tw=(
    www.pccu.edu.tw www.ntcu.edu.tw www.twnic.tw www.kingbus.com.tw www.hlc.edu.tw
    www.cyc.edu.tw www.ntou.edu.tw www.nutn.edu.tw www.pu.edu.tw www.nuk.edu.tw
    www.ntust.edu.tw www.ncu.edu.tw www.usc.edu.tw www.nqu.edu.tw www.nttu.edu.tw
)
_sni_pool_kr=(
    www.syu.ac.kr www.tvchosun.com www.obs.co.kr www.seoul.co.kr www.imbc.com
    www.sunmoon.ac.kr www.itworld.co.kr www.chosun.com www.khan.co.kr www.naver.com
    www.ubc.co.kr www.donga.com www.kakao.com www.news1.kr www.krx.co.kr
)
_sni_pool_gb=(
    www.strath.ac.uk www.reading.ac.uk www.bangor.ac.uk www.lse.ac.uk www.nottingham.ac.uk
    www.hw.ac.uk www.plymouth.ac.uk www.leeds.ac.uk www.hud.ac.uk www.sunderland.ac.uk
    www.chester.ac.uk www.birmingham.ac.uk www.cumbria.ac.uk www.derby.ac.uk www.brookes.ac.uk
    www.uos.ac.uk www.bcu.ac.uk www.lincoln.ac.uk www.kcl.ac.uk www.hull.ac.uk
)
_sni_pool_de=(
    www.fau.de www.hu-berlin.de www.uni-goettingen.de www.uni-stuttgart.de www.uni-ulm.de
    www.uni-mainz.de www.uni-jena.de www.uni-passau.de www.uni-siegen.de www.uni-leipzig.de
    www.fraunhofer.de www.uni-erfurt.de www.uni-rostock.de www.uni-greifswald.de www.uni-regensburg.de
    www.uni-magdeburg.de www.tu-dortmund.de www.tu-braunschweig.de www.helmholtz.de www.uni-marburg.de
)
_sni_pool_nl=(
    www.rijksoverheid.nl www.wur.nl www.arnhem.nl www.naturalis.nl www.centraalmuseum.nl
    www.cbs.nl www.aeres.nl www.concertgebouw.nl www.uva.nl www.breda.nl
    www.deltares.nl www.fontys.nl www.surf.nl www.maastrichtuniversity.nl www.hogeschoolrotterdam.nl
    www.almere.nl www.deventer.nl www.ret.nl www.tilburg.nl www.utwente.nl
)
_sni_pool_eu=(
    www.polimi.it www.univie.ac.at www.uio.no www.unibe.ch www.oru.se
    www.hkr.se www.ulb.be www.sciencespo.fr www.cvut.cz www.ugent.be
    www.u-bordeaux.fr www.chalmers.se www.kth.se www.polytechnique.edu www.univ-nantes.fr
)
_sni_pool_de_merged=("${_sni_pool_de[@]}" "${_sni_pool_eu[@]}")
_sni_pool_nl_merged=("${_sni_pool_nl[@]}" "${_sni_pool_eu[@]}")
_sni_pool_gb_merged=("${_sni_pool_gb[@]}" "${_sni_pool_eu[@]}")
_sni_pool_global=(
    www.kit.edu www.unb.ca www.hit-u.ac.jp www.kau.se www.st-andrews.ac.uk
    www.bgu.ac.il www.haifa.ac.il www.utm.my www.iisc.ac.in www.pucp.edu.pe
    www.tau.ac.il www.ipn.mx www.uow.edu.au www.rmit.edu.au www.curtin.edu.au
)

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
    gb) pool=("${_sni_pool_gb_merged[@]}") ;;
    de) pool=("${_sni_pool_de_merged[@]}") ;;
    nl) pool=("${_sni_pool_nl_merged[@]}") ;;
    eu) pool=("${_sni_pool_eu[@]}") ;;
    *) pool=("${_sni_pool_global[@]}") ;;
    esac
    sni_dedup_pool "${pool[@]}"
}

sni_global_pool() {
    printf '%s\n' "${_sni_pool_global[@]}"
}

# Region pool followed by the overseas non-public-CDN/cloud-edge global fallback pool.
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

# TLS 1.3 + ALPN h2 handshake detail.
# Prints "ok <rtt_ms>", "tls13-fail", or "h2-fail" so callers can report the
# exact failure stage. Covers classic and -brief style OpenSSL protocol lines as
# well as the "New, TLSv1.3, Cipher is ..." / "Reused, TLSv1.3, ..." handshake
# summary lines that OpenSSL 3.0.x prints when stdin hits EOF before the
# post-handshake NewSessionTicket, which suppresses the whole SSL-Session block.
sni_probe_tls13_h2_detail() {
    local host=$1 start end output nl=$'\n'
    [[ $host ]] || return 1
    start=$(_sni_now_ms)
    if ! output=$(
        set -o pipefail
        _sni_no_proxy timeout "$_sni_probe_timeout" openssl s_client \
            -connect "$host:443" -servername "$host" -alpn h2 -tls1_3 </dev/null 2>/dev/null | tr -d '\0'
    ); then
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
sni_probe_edge_detail() {
    local host=$1 headers url platform
    local -a opts=(--no-check-certificate -q -S --spider -T "$_sni_head_timeout" -t 1)
    [[ $host ]] || return 1
    sni_wget_detect_max_redirect
    if [[ $_sni_wget_max_redirect == 1 ]]; then
        opts+=(--max-redirect=0)
    fi
    url="https://$host/"
    headers=$(_sni_no_proxy timeout "$_sni_head_timeout" wget "${opts[@]}" "$url" 2>&1 >/dev/null) || :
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

# Non-TTY no-argument flow: rank the pools, then quad-check the lowest-RTT
# candidate without ever waiting for input.
sni_check_auto() {
    local domain
    _sni_prepare_ranked_candidates
    if ((${#_sni_rank_domains[@]} == 0)); then
        msg '\n候选池测速全部未命中：当前地区本土池与全球兜底池均无通过 SNI 本地快筛的域名。'
        return 1
    fi
    sni_render_ranked_candidates
    domain=${_sni_rank_domains[0]}
    msg "\n自动选择延迟最低的候选: $domain（${_sni_rank_rtts[0]} ms）"
    sni_quad_check "$domain"
}

# TTY no-argument flow: show the grouped ranking, then quad-check the chosen
# number, the default #1, or any custom domain until q/0 exits.
sni_check_interactive() {
    local choice domain
    _sni_prepare_ranked_candidates
    if ((${#_sni_rank_domains[@]} == 0)); then
        msg '\n候选池测速全部未命中：当前地区本土池与全球兜底池均无通过 SNI 本地快筛的域名。'
        return 1
    fi
    sni_render_ranked_candidates
    while :; do
        printf '\n请输入编号（回车默认 1），或直接输入自定义域名（q/0 退出）: '
        form_read -r choice || return 1
        case $choice in
        '') choice=1 ;;
        q | Q | 0) return 0 ;;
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
                "手动输入自定义域名（含四重体检）"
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
            '手动输入自定义域名（含四重体检）' \
            '快速免测默认'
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
