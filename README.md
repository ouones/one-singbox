# one-singbox

<p align="center">
  <img src="assets/readme/hero.png" width="100%" alt="one-singbox：sing-box 安装与终端管理工具，通过 sb 菜单、节点命令和端口转发命令管理 Linux 服务器上的配置。">
</p>

## 介绍

**one-singbox 是面向 Linux 服务器的 sing-box 安装与终端管理工具。** 通过交互式菜单和快捷命令 `sb`，管理代理节点、节点出站方式、TCP/UDP 端口转发及日常维护。

从[安装教程](#教程)开始，已有安装可直接查看[常用命令](#命令行)。

**one-singbox** 是由 **ouones** 维护的 sing-box 安装与终端管理脚本，围绕节点管理、节点出站、端口转发及日常维护持续开发。

| 能力 | 可以做什么 |
| --- | --- |
| 多协议节点管理 | 新增、修改、查看和删除多个节点，支持 VLESS-REALITY、TUIC、Trojan、Hysteria2、AnyTLS、Shadowsocks、VMess 等协议与部分传输组合。 |
| Snell 支持 | 创建和管理 Snell v6/v5 节点，导出 `snell://` URI 与 Surge 配置。 |
| 节点出站 | 为本机节点选择 IPv4/IPv6 直连方式，或通过 SS、VLESS 分享链接配置代理出站。 |
| TCP/UDP 端口转发 | 使用 sing-box 原生 `direct` 入站，将本地端口转发到固定的远端地址和端口。 |
| 日常维护 | 查看服务状态，更新脚本与内核，管理日志容量，为支持分享的节点显示二维码。 |

<p align="center">
  <img src="assets/readme/capabilities.png" width="100%" alt="功能关系示意：客户端连接本机代理节点后，使用所选直连或 SS、VLESS 代理出站；端口转发则把本地 TCP/UDP 端口转发到固定远端。">
</p>

节点出站与端口转发分别管理：前者决定本机代理节点的流量如何发出，后者转发一个本地端口到固定目标。协议、版本与分享限制见[详细使用说明](docs/usage.md)。

## 可靠性与维护

- **升级不炸**：更新脚本或内核前先校验配置，替换失败自动恢复；更新脚本不改动现有节点配置。
- **改配置不丢**：节点与路由修改采用原子写入与校验，服务重启失败时回滚相关配置并恢复服务。
- **可验证**：项目自带离线回归测试与静态检查，发布前通过自动化门禁。

## 教程

### 安装条件

- 使用 **root** 用户，在可运行 Bash 的 Linux 服务器上操作；下面的安装命令需要 `wget`。
- CPU 架构为 **amd64/x86_64** 或 **arm64/aarch64**。
- 系统具有 `apt-get`、`yum`、`zypper` 或 `apk` 包管理器之一，并运行 **systemd** 或 **OpenRC**。
- 服务器能够下载 GitHub 上的脚本、内核及相关依赖。

one-singbox 依赖 systemd 或 OpenRC 托管 sing-box 服务，不提供无 init 的 direct 后台运行模式；未检测到服务管理器时会在安装与运行时明确提示。容器环境请使用带 systemd 的镜像，或自行运行 sing-box。

以上是安装脚本检查的环境条件，不代表所有发行版版本均已逐一测试。Alpine 等精简环境需先准备 Bash 和 `wget`，再在 Bash 中执行安装命令。

安装时会按物理内存与容器 cgroup 上限为 sing-box 服务写入 `GOMEMLIMIT` 内存软限制（约为可用内存的 5/16，下限 32 MiB；例如 128 MB 内存约 40 MiB），降低低配机器被 OOM 终止的风险。该限制是 Go 运行时的软限制，仍需为系统和内核留出内存余量。

### 安装并进入菜单

在 Bash 中执行：

```bash
bash <(wget -qO- -o- https://github.com/ouones/one-singbox/raw/main/install.sh)
```

安装过程会自动创建一个 **VLESS-REALITY** 节点，并显示节点信息。安装完成后，运行：

```bash
sb
```

首页按任务分为“节点管理”“TCP/UDP 端口转发”“服务控制”“更新软件”和“系统工具”等入口，同时显示系统发行版、init 模式、内核状态、节点数量与日志占用；**服务运行状态不代表外网连通性**。

one-singbox 最低支持 sing-box 内核 **1.14.0**；低于该版本时脚本会拒绝运行，请先执行 `sb update core` 升级。

### 443 SNI 分流

使用外部前置时，请自行维护分流并调整分享链接；参见[外部前置与节点监听](docs/usage.md#外部前置与节点监听)。

### 创建节点并获取分享信息

可直接使用安装时生成的节点；需要其他协议或更多节点时，再按以下步骤新增。

1. 运行 `sb`，选择“节点管理”→“添加节点”，再按提示选择协议、填写参数。
2. 创建后查看节点详情；也可从“节点管理”→“查看节点信息”重新选择节点。
3. 复制分享链接到支持该协议的客户端，或扫描详情中的二维码。Snell 提供 URI 和 Surge 配置，不生成二维码。
4. 根据所选协议，在服务器防火墙和云安全组中放行实际使用的 TCP/UDP 端口，再从客户端连接验证。

也可以直接指定协议添加，例如：

```bash
sb add snell
```

Snell 创建需要 sing-box 内核 **1.14.0 或更高版本**，默认创建 v6；AnyTLS 需要 **1.12.0 或更高版本**。需要域名及自动 TLS 的配置，请先阅读[协议与 TLS 条件](docs/usage.md#协议与-tls)。

更多操作见[使用说明](docs/usage.md)：[节点出站](docs/usage.md#节点出站)、[端口转发](docs/usage.md#端口转发)、[二维码](docs/usage.md#二维码与分享)、[日志管理](docs/usage.md#日志与容量限制)。端口转发无内置认证，使用前应通过防火墙或网络 ACL 限制来源。

## 命令行

下表中的 `节点名` 是脚本中显示的节点配置名，`本地端口` 是已有端口转发使用的监听端口，执行时请替换为实际值。运行 `sb` 可进入首页；省略部分参数时，脚本会交互询问。

### 节点管理

| 操作 | 命令 |
| --- | --- |
| 选择协议添加节点 | `sb add` |
| 添加 Snell 节点 | `sb add snell` |
| 修改节点 | `sb c 节点名` |
| 查看节点信息 | `sb info 节点名` |
| 查看分享链接 | `sb url 节点名` |
| 显示二维码（Snell 除外） | `sb qr 节点名` |
| 删除节点 | `sb del 节点名` |

**命令行 `sb del` 和 `sb ddel` 会立即删除节点，无需再次确认；从面板删除节点时会先显示确认提示。**

### 节点出站

| 操作 | 命令 |
| --- | --- |
| 更改节点出站方式 | `sb c 节点名 outbound` |

### 端口转发

| 操作 | 命令 |
| --- | --- |
| 交互添加端口转发 | `sb relay add` |
| 列出端口转发 | `sb relay list` |
| 查看端口转发 | `sb relay info 本地端口` |
| 删除端口转发 | `sb relay delete 本地端口` |

**端口转发无内置认证；面板删除端口转发时会先确认，命令行 `sb relay delete` 会立即删除。**

### 服务维护

| 操作 | 命令 |
| --- | --- |
| 查看服务状态 | `sb status` |
| 启动服务 | `sb start` |
| 停止服务 | `sb stop` |
| 重启服务 | `sb restart` |
| 查看日志 | `sb log` |
| 更新管理脚本 | `sb update sh` |
| 更新 sing-box 内核 | `sb update core` |

完整命令、参数和别名以当前安装版本的帮助为准：

```bash
sb help
```

`sb` 与管理脚本的 `sing-box` 入口等价；运行内核命令可使用 `sb bin`，例如 `sb bin version`。更多示例见[详细使用说明](docs/usage.md)。

## 致谢

- [SagerNet/sing-box](https://github.com/SagerNet/sing-box)：代理与转发内核。
- [Caddy](https://github.com/caddyserver/caddy)：相关 TLS 配置使用的 Web 服务。
- [libqrencode](https://github.com/fukuchi/libqrencode)：终端二维码生成工具。

许可证见 [LICENSE](LICENSE)。问题反馈请提交到[本项目 Issues](https://github.com/ouones/one-singbox/issues)，并附脚本/内核版本、系统环境和已隐去凭据的错误信息。
