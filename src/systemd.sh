# detect init system
[[ ${is_systemd+x} ]] || is_systemd=$(type -P systemctl)
[[ ${is_openrc+x} ]] || is_openrc=$(type -P rc-service)

install_service() {
    if [[ $is_systemd ]]; then
        install_service_systemd "$1"
    elif [[ $is_openrc ]]; then
        install_service_openrc "$1"
    fi
}

core_gomemlimit_mb() {
    local mem_kb= value limit_bytes=0 limit_mb gomemlimit_mb cgroup_file
    if [[ -r ${is_meminfo:-/proc/meminfo} ]]; then
        mem_kb=$(awk '/^MemTotal:/ {print $2; exit}' "${is_meminfo:-/proc/meminfo}" 2>/dev/null)
    fi
    if [[ $mem_kb =~ ^[0-9]+$ ]] && (( mem_kb > 0 )); then
        limit_bytes=$((mem_kb * 1024))
    fi
    for cgroup_file in \
        "${is_cgroup_v2_memory_max:-/sys/fs/cgroup/memory.max}" \
        "${is_cgroup_v1_memory_limit:-/sys/fs/cgroup/memory/memory.limit_in_bytes}"; do
        [[ -r $cgroup_file ]] || continue
        value=$(<"$cgroup_file")
        [[ $value =~ ^[0-9]+$ ]] || continue
        (( value > 0 && value < 1152921504606846976 )) || continue
        if (( limit_bytes == 0 || value < limit_bytes )); then
            limit_bytes=$value
        fi
    done
    (( limit_bytes > 0 )) || return 1
    limit_mb=$((limit_bytes / 1048576))
    (( limit_mb > 0 )) || limit_mb=1
    gomemlimit_mb=$((limit_mb * 5 / 16))
    (( gomemlimit_mb < 32 )) && gomemlimit_mb=32
    printf '%s\n' "$gomemlimit_mb"
}

core_service_memory_limit_sync() {
    [[ ${is_core_dir:-/etc/sing-box} == /etc/sing-box ]] || return 0
    local service_file
    if [[ $is_systemd ]]; then
        service_file=/lib/systemd/system/$is_core.service
    elif [[ $is_openrc ]]; then
        service_file=/etc/init.d/$is_core
    else
        return 0
    fi
    [[ -f $service_file ]] || return 0
    grep -q 'GOMEMLIMIT=' "$service_file" && return 0
    core_gomemlimit_mb >/dev/null || return 0
    install_service "$is_core" &>/dev/null || return 0
}

install_service_systemd() {
    case $1 in
    "$is_core")
        is_doc_site=https://sing-box.sagernet.org/
        local gomemlimit_mb= gomemlimit_env=
        if gomemlimit_mb=$(core_gomemlimit_mb); then
            gomemlimit_env="Environment=\"GOMEMLIMIT=${gomemlimit_mb}MiB\""
        fi
        cat >"/lib/systemd/system/$is_core.service" <<<"
[Unit]
Description=$is_core_name Service
Documentation=$is_doc_site
After=network.target nss-lookup.target

[Service]
#User=nobody
User=root
$gomemlimit_env
NoNewPrivileges=true
ExecStart=$is_core_bin run -c $is_config_json -C $is_conf_dir
Restart=on-failure
RestartPreventExitStatus=23
LimitNPROC=10000
LimitNOFILE=1048576
PrivateTmp=true
ProtectSystem=full
#CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
#AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE

[Install]
WantedBy=multi-user.target"
        ;;
    caddy)
        cat >/lib/systemd/system/caddy.service <<<"
#https://github.com/caddyserver/dist/blob/master/init/caddy.service
[Unit]
Description=Caddy
Documentation=https://caddyserver.com/docs/
After=network.target network-online.target
Requires=network-online.target

[Service]
Type=notify
User=root
Group=root
ExecStart=$is_caddy_bin run --environ --config $is_caddyfile --adapter caddyfile
ExecReload=$is_caddy_bin reload --config $is_caddyfile --adapter caddyfile
TimeoutStopSec=5s
LimitNPROC=10000
LimitNOFILE=1048576
PrivateTmp=true
ProtectSystem=full
#AmbientCapabilities=CAP_NET_BIND_SERVICE

[Install]
WantedBy=multi-user.target"
        ;;
    esac

    # enable, reload
    systemctl enable "$1"
    systemctl daemon-reload
}

install_service_openrc() {
    case $1 in
    "$is_core")
        local gomemlimit_mb= gomemlimit_export=
        if gomemlimit_mb=$(core_gomemlimit_mb); then
            gomemlimit_export="export GOMEMLIMIT=\"${gomemlimit_mb}MiB\""
        fi
        cat >"/etc/init.d/$is_core" <<EOF
#!/sbin/openrc-run

name="$is_core_name"
description="$is_core_name Service"
$gomemlimit_export

command="$is_core_bin"
command_args="run -c $is_config_json -C $is_conf_dir"
command_background=true
pidfile="/run/\${RC_SVCNAME}.pid"
output_log="/var/log/$is_core/access.log"
error_log="/var/log/$is_core/error.log"

supervisor=supervise-daemon

depend() {
    need net
    after firewall
}
EOF
        chmod +x "/etc/init.d/$is_core"
        ;;
    caddy)
        cat >/etc/init.d/caddy <<EOF
#!/sbin/openrc-run

name="Caddy"
description="Caddy web server"

command="$is_caddy_bin"
command_args="run --environ --config $is_caddyfile --adapter caddyfile"
command_background=true
pidfile="/run/\${RC_SVCNAME}.pid"

supervisor=supervise-daemon

depend() {
    need net
    after firewall
}
EOF
        chmod +x /etc/init.d/caddy
        ;;
    esac

    # enable
    rc-update add "$1" default
}
