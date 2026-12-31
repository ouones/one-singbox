#!/usr/bin/env bash
set -o pipefail

repo_root=$(cd "$(dirname "$0")" && pwd)
workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

mkdir -p "$workdir/systemd" "$workdir/init.d" "$workdir/bin"
sed -e "s|/lib/systemd/system|$workdir/systemd|g" \
    -e "s|/etc/init.d|$workdir/init.d|g" \
    "$repo_root/src/systemd.sh" >"$workdir/systemd.sh"

cat >"$workdir/bin/systemctl" <<'FAKE_SYS'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${SERVICE_LOG:?}"
exit 0
FAKE_SYS
cat >"$workdir/bin/rc-update" <<'FAKE_RC'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${SERVICE_LOG:?}"
exit 0
FAKE_RC
chmod +x "$workdir/bin/systemctl" "$workdir/bin/rc-update"
export PATH="$workdir/bin:$PATH"

write_meminfo() {
    printf 'MemTotal:       %s kB\n' "$1" >"$workdir/meminfo"
}
write_cgroup() {
    printf '%s\n' "$2" >"$workdir/$1"
}

SERVICE_LOG="$workdir/services.log"
export SERVICE_LOG
: >"$SERVICE_LOG"

is_systemd=1
is_openrc=
is_core=sing-box
is_core_name=sing-box
is_core_bin=/etc/sing-box/bin/sing-box
is_config_json=/etc/sing-box/config.json
is_conf_dir=/etc/sing-box/conf
is_core_dir=/etc/sing-box
is_caddy_bin=/usr/local/bin/caddy
is_caddyfile=/etc/caddy/Caddyfile
is_meminfo="$workdir/meminfo"
is_cgroup_v2_memory_max="$workdir/cgroup.max"
is_cgroup_v1_memory_limit="$workdir/cgroup.v1"
source "$workdir/systemd.sh"

expect_limit() {
    local expected=$1 label=$2 actual
    actual=$(core_gomemlimit_mb) || fail "$label: memory limit calculation failed"
    [[ $actual == "$expected" ]] || fail "$label: expected ${expected}MiB, got ${actual}MiB"
}

rm -f "$workdir/cgroup.max" "$workdir/cgroup.v1"
write_meminfo 131072
expect_limit 40 '128 MiB host'

write_meminfo 524288
write_cgroup cgroup.max 134217728
expect_limit 40 'cgroup v2 caps host at 128 MiB'

write_cgroup cgroup.max max
write_cgroup cgroup.v1 67108864
expect_limit 32 'cgroup v1 64 MiB hits 32 MiB floor'

write_cgroup cgroup.v1 9223372036854771712
expect_limit 160 'unlimited cgroup falls back to host memory'

write_meminfo 4194304
rm -f "$workdir/cgroup.max" "$workdir/cgroup.v1"
expect_limit 1280 '4 GiB host'

# Systemd service receives a soft GOMEMLIMIT derived from the smallest memory boundary.
write_meminfo 131072
rm -f "$workdir/cgroup.max" "$workdir/cgroup.v1"
: >"$SERVICE_LOG"
install_service "$is_core" || fail 'systemd core install failed'
unit="$workdir/systemd/sing-box.service"
[[ -f $unit ]] || fail 'systemd unit was not created'
grep -Fxq 'Environment="GOMEMLIMIT=40MiB"' "$unit" || fail "systemd unit missing GOMEMLIMIT: $(<"$unit")"
grep -qx 'enable sing-box' "$SERVICE_LOG" || fail 'systemd install did not enable service'
grep -qx 'daemon-reload' "$SERVICE_LOG" || fail 'systemd install did not reload units'

install_service caddy || fail 'systemd caddy install failed'
if grep -q 'GOMEMLIMIT' "$workdir/systemd/caddy.service"; then
    fail 'caddy unit must not receive sing-box GOMEMLIMIT'
fi

# Existing unit without GOMEMLIMIT is refreshed once; updated units are left alone.
cat >"$unit" <<'OLD'
[Service]
User=root
OLD
: >"$SERVICE_LOG"
core_service_memory_limit_sync || fail 'service memory sync failed'
grep -Fxq 'Environment="GOMEMLIMIT=40MiB"' "$unit" || fail 'service sync did not refresh legacy unit'
grep -qx 'daemon-reload' "$SERVICE_LOG" || fail 'service sync did not reload units'
cp "$unit" "$workdir/unit.after-sync"
: >"$SERVICE_LOG"
core_service_memory_limit_sync || fail 'service memory sync should stay idempotent'
cmp -s "$unit" "$workdir/unit.after-sync" || fail 'service sync rewrote an already updated unit'
[[ ! -s $SERVICE_LOG ]] || fail "service sync called service manager for updated unit: $(<"$SERVICE_LOG")"

# Custom install roots (used by isolated test fixtures) never touch system units.
rm -f "$unit"
mkdir -p "$workdir/custom/systemd"
is_core_dir="$workdir/custom"
sed -e "s|$workdir/systemd|$workdir/custom/systemd|g" "$workdir/systemd.sh" >"$workdir/systemd-custom.sh"
(
    is_core_dir="$workdir/custom"
    source "$workdir/systemd-custom.sh"
    core_service_memory_limit_sync
) || fail 'custom-root sync failed'
[[ ! -e $workdir/custom/systemd/sing-box.service ]] || fail 'custom-root sync wrote a host service unit'

# OpenRC service exports GOMEMLIMIT for supervise-daemon.
is_systemd=
is_openrc=1
write_meminfo 131072
rm -f "$workdir/cgroup.max" "$workdir/cgroup.v1"
: >"$SERVICE_LOG"
install_service "$is_core" || fail 'openrc core install failed'
openrc_unit="$workdir/init.d/sing-box"
[[ -f $openrc_unit ]] || fail 'openrc service was not created'
grep -Fxq 'export GOMEMLIMIT="40MiB"' "$openrc_unit" || fail "openrc service missing GOMEMLIMIT: $(<"$openrc_unit")"
grep -qx 'add sing-box default' "$SERVICE_LOG" || fail 'openrc install did not enable service'

install_service caddy || fail 'openrc caddy install failed'
if grep -q 'GOMEMLIMIT' "$workdir/init.d/caddy"; then
    fail 'caddy openrc service must not receive sing-box GOMEMLIMIT'
fi

echo 'PASS: GOMEMLIMIT memory soft limit calculation and service injection'
