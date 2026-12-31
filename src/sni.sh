# REALITY SNI shared HTTP helpers, location lookup, and candidate pools.

_sni_location_timeout=10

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
