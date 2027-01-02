#!/usr/bin/env bash
set -o pipefail

repo_root=$(cd "$(dirname "$0")" && pwd)
workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

case_dir="$workdir/case"
mkdir -p "$case_dir/core/bin" "$case_dir/conf/.quan-meta" "$case_dir/log" "$case_dir/bin"
printf '200\n' >"$case_dir/core/log-limit-mb"
printf 'PRETTY_NAME="Test Linux 9"\n' >"$case_dir/os-release"
printf '1024\n' >"$case_dir/log/access.log"
printf '{"inbounds":[]}\n' >"$case_dir/conf/node-a.json"
printf '{"inbounds":[]}\n' >"$case_dir/conf/node-b.json"
printf '{"inbounds":[]}\n' >"$case_dir/conf/relay-20000.json"
printf '{"inbounds":[]}\n' >"$case_dir/conf/dynamic-port-1-link.json"

cat >"$case_dir/bin/systemctl" <<'FAKE_SYS'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${SERVICE_LOG:?}"
if [[ $1 == is-active ]]; then
    printf 'active\n'
    exit 0
fi
exit 0
FAKE_SYS
chmod +x "$case_dir/bin/systemctl"

SERVICE_LOG="$case_dir/services.log"
export SERVICE_LOG
: >"$SERVICE_LOG"

output=$(
    PATH="$case_dir/bin:$PATH" bash <<CASE
set -o pipefail
is_core_dir="$case_dir/core"
is_conf_dir="$case_dir/conf"
is_log_dir="$case_dir/log"
is_sh_dir="$repo_root"
is_config_json="$case_dir/core/config.json"
is_core_bin=/bin/true
is_core_ver=1.14.4
is_sh_ver=test
source "$repo_root/src/core.sh"
is_os_release="$case_dir/os-release"
is_systemd=1
is_openrc=
qrcode_dependency_checked() { return 0; }
qrcode_dependency_install() { return 0; }
core_status_read() { is_core_state=running; is_core_status=GREEN运行中; }
is_main_menu <<< '0'
CASE
) || fail "main menu failed: $output"

[[ $output == *'系统环境：Test Linux 9 / init 模式：systemd'* ]] || fail "homepage missing distro/init summary: $output"
[[ $output == *'sing-box 内核：1.14.4 (GREEN运行中)'* ]] || fail "homepage missing core status: $output"
[[ $output == *'节点数量：2'* ]] || fail "homepage node count should exclude relay and dynamic-port files: $output"
[[ $output == *'日志占用：0.00 MB / 上限 200 MB'* ]] || fail "homepage missing log usage: $output"
[[ $output == *'节点数量：2 | 日志占用：0.00 MB / 上限 200 MB'* ]] || fail "homepage combines node count and log usage on one line: $output"
[[ $output != *'服务状态仅反映服务管理器结果，不代表外网连通性。'* ]] || fail "homepage should not carry the connectivity disclaimer: $output"
[[ $output != *'问题反馈：'* ]] || fail "homepage should not carry the feedback link: $output"
for item in '1) 节点管理' '2) 端口转发' '3) 内核服务' '4) 软件更新' '5) 系统工具' '6) 帮助与反馈' '7) '; do
    [[ $output == *"$item"* ]] || fail "homepage missing menu entry '$item': $output"
done
[[ $output != *'关于'* ]] || fail "homepage must not show the removed about entry: $output"

# Stopped service shows an action hint pointing at the kernel service menu.
output=$(
    PATH="$case_dir/bin:$PATH" bash <<CASE
set -o pipefail
is_core_dir="$case_dir/core"
is_conf_dir="$case_dir/conf"
is_log_dir="$case_dir/log"
is_sh_dir="$repo_root"
is_config_json="$case_dir/core/config.json"
is_core_bin=/bin/true
is_core_ver=1.14.4
is_sh_ver=test
source "$repo_root/src/core.sh"
is_os_release="$case_dir/os-release"
is_systemd=1
qrcode_dependency_checked() { return 0; }
qrcode_dependency_install() { return 0; }
core_status_read() { is_core_state=stopped; is_core_status=RED已停止; is_core_stop=1; }
is_main_menu <<< '0'
CASE
) || fail "main menu stopped-state case failed: $output"
[[ $output == *'服务已停止，进入 3) 内核服务 启动'* ]] || fail "homepage missing stopped-service action hint: $output"

# OpenRC init label is reported without querying unrelated services.
output=$(
    PATH="$case_dir/bin:$PATH" bash <<CASE
set -o pipefail
is_core_dir="$case_dir/core"
is_conf_dir="$case_dir/conf"
is_log_dir="$case_dir/log"
is_sh_dir="$repo_root"
is_config_json="$case_dir/core/config.json"
is_core_bin=/bin/true
is_core_ver=1.14.4
is_sh_ver=test
source "$repo_root/src/core.sh"
is_os_release="$case_dir/missing-os-release"
is_systemd=
is_openrc=1
qrcode_dependency_checked() { return 0; }
qrcode_dependency_install() { return 0; }
core_status_read() { is_core_state=running; is_core_status=GREEN运行中; }
is_main_menu <<< '0'
CASE
) || fail "main menu OpenRC case failed: $output"
[[ $output == *'系统环境：未知 / init 模式：openrc'* ]] || fail "homepage should fall back to 未知 distro: $output"

echo 'PASS: homepage status summary'
