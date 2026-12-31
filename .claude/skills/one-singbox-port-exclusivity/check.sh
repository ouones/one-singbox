#!/usr/bin/env bash
# Bounded model-based verification of saved-config port exclusivity.
#
# Scope (see SKILL.md for the full record):
#   - real code in src/core.sh / src/node.sh / src/relay.sh / src/route.sh
#   - operations: add ss, add snell, relay add, change node port
#   - ports: 10001, 10002; sequences up to length 3
#   - service stopped: live-listener checks (node_port_used, is_port_used) return "free"
#   - fake sing-box check accepts candidates (real sing-box 1.14.10 also accepts
#     duplicate listen_port across files)
#
# Exit codes: 0 = property holds in scope; 1 = conflict found (finding); 2 = setup error.
set -o pipefail

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo_root=${1:-$(cd "$script_dir/../../.." && pwd)}
ports=(10001 10002)
max_depth=${MAX_DEPTH:-3}

[[ -f $repo_root/src/core.sh ]] || { echo "ERROR: cannot find src/core.sh under $repo_root" >&2; exit 2; }

source "$repo_root/src/core.sh"

fake_core=$(mktemp) || exit 2
cat >"$fake_core" <<'FAKE'
#!/usr/bin/env bash
case ${1:-} in
version) printf 'sing-box version 1.14.10\n' ;;
check) exit 0 ;;
esac
FAKE
chmod +x "$fake_core" || exit 2

# Model service stopped / no active listener: saved configs are the source of truth.
node_port_used() { :; }
is_port_used() { return 1; }
manage_restart_checked() { return 0; }
systemctl() {
    case ${1:-} in
    restart) return 0 ;;
    is-active) return 0 ;;
    show) printf '12345\n' ;;
    *) return 1 ;;
    esac
}
sleep() { command sleep 0.001; }

work=$(mktemp -d) || exit 2
trap 'rm -rf "$work" "$fake_core"' EXIT

# Print a conflict description if two saved inbounds share a port with overlapping transport.
check_conflict() {
    local conf_dir=$1
    local -a files=()
    shopt -s nullglob
    files=("$conf_dir"/*.json)
    shopt -u nullglob
    ((${#files[@]} == 0)) && return 0
    local f line
    for f in "${files[@]}"; do
        jq -r --arg name "${f##*/}" '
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
            .inbounds[]? | [ $name, (.listen_port | tostring), (if listens_tcp then "tcp" else "-" end), (if listens_udp then "udp" else "-" end) ] | @tsv
        ' "$f" 2>/dev/null || true
    done | awk '
        {
            name = $1; port = $2; tcp = ($3 == "tcp"); udp = ($4 == "udp")
            for (i = 1; i <= n; i++) {
                if (P[i] == port && ((T[i] && tcp) || (U[i] && udp))) {
                    proto = (T[i] && tcp) ? "tcp" : "udp"
                    print "port " port " (" N[i] " vs " name ", " proto ")"
                    found = 1
                    exit 0
                }
            }
            n++; P[n] = port; T[n] = tcp; U[n] = udp; N[n] = name
        }
        END { exit(found ? 0 : 1) }
    '
}

# Run one operation against a copy of state_dir (contains conf/ and config.json).
# Prints: rc|state_key|conflict|new_state_dir
run_transition() {
    local state_dir=$1 op=$2 arg1=$3 arg2=$4
    local case_dir result
    case_dir=$(mktemp -d "$work/state.XXXXXX") || return 1
    cp -a "$state_dir"/. "$case_dir"/ 2>/dev/null || true
    result=$(
        set +e
        is_core_dir="$case_dir/core"
        is_conf_dir="$case_dir/conf"
        is_config_json="$case_dir/config.json"
        mkdir -p "$is_conf_dir"
        is_core_bin="$fake_core"
        is_core_ver=1.14.10
        is_systemd=1
        is_core=sing-box
        ip=203.0.113.10
        is_dont_get_ip=1
        is_dont_auto_exit=1
        is_dont_show_info=1
        case $op in
        add_ss) main add ss "$arg1" pass123 aes-128-gcm >/dev/null 2>&1 ;;
        add_snell) main add snell "$arg1" supplied-psk-123 5 >/dev/null 2>&1 ;;
        add_relay) main relay add "$arg1" 203.0.113.10 20000 >/dev/null 2>&1 ;;
        change_port) main change "$arg1" port "$arg2" >/dev/null 2>&1 ;;
        esac
        rc=$?
        shopt -s nullglob
        local -a cfiles=("$is_conf_dir"/*.json)
        shopt -u nullglob
        local key=
        for f in "${cfiles[@]}"; do key+="${f##*/},"; done
        conflict=$(check_conflict "$is_conf_dir")
        printf '%s|%s|%s' "$rc" "$key" "$conflict"
    )
    printf '%s|%s\n' "$result" "$case_dir"
}

declare -A seen=()
declare -a queue=() queue_depth=() queue_path=()
start_dir="$work/start"
mkdir -p "$start_dir/conf" || exit 2
printf '{"outbounds":[{"tag":"direct","type":"direct"}]}\n' >"$start_dir/config.json"
seen["EMPTY"]=1
queue+=("$start_dir")
queue_depth+=(0)
queue_path+=("")

transitions=0
while ((${#queue[@]} > 0)); do
    state_dir=${queue[0]}
    depth=${queue_depth[0]}
    path=${queue_path[0]}
    queue=("${queue[@]:1}")
    queue_depth=("${queue_depth[@]:1}")
    queue_path=("${queue_path[@]:1}")
    [[ -n $state_dir ]] || continue
    ((depth >= max_depth)) && continue

    ops=()
    for p in "${ports[@]}"; do
        ops+=("add_ss|$p|")
        ops+=("add_snell|$p|")
        ops+=("add_relay|$p|")
    done
    shopt -s nullglob
    for f in "$state_dir"/conf/*.json; do
        b=${f##*/}
        [[ $b == relay-*.json ]] && continue
        for p in "${ports[@]}"; do
            ops+=("change_port|$b|$p")
        done
    done
    shopt -u nullglob

    for entry in "${ops[@]}"; do
        IFS='|' read -r op a1 a2 <<<"$entry"
        result=$(run_transition "$state_dir" "$op" "$a1" "$a2")
        IFS='|' read -r rc key conflict new_dir <<<"$result"
        transitions=$((transitions + 1))
        case $op in
        add_ss) label="add ss $a1" ;;
        add_snell) label="add snell $a1" ;;
        add_relay) label="relay add $a1" ;;
        change_port) label="change $a1 port $a2" ;;
        esac
        status=ok
        [[ $rc == 0 ]] || status="rejected"
        new_path="$path${path:+ -> }$label ($status)"
        if [[ -n $conflict ]]; then
            echo "FAIL: saved configs conflict on $conflict"
            echo "sequence: $new_path"
            echo "checked $transitions transitions, ${#seen[@]} states, depth <= $max_depth, ports ${ports[*]}"
            rm -rf "$new_dir"
            exit 1
        fi
        seen_key=${key:-EMPTY}
        if [[ $rc == 0 && -z ${seen[$seen_key]:-} ]]; then
            seen[$seen_key]=1
            queue+=("$new_dir")
            queue_depth+=($((depth + 1)))
            queue_path+=("$new_path")
        else
            rm -rf "$new_dir"
        fi
    done
done

echo "PASS: saved-config port exclusivity holds in scope ($transitions transitions, ${#seen[@]} states, depth <= $max_depth, ports ${ports[*]})"
exit 0
