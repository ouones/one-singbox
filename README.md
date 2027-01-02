# one-singbox

<img src="assets/readme/hero.svg" width="100%" alt="one-singbox 一键安装与终端管理。输入 sb 打开面板，选择协议即可按提示创建节点。">

## 介绍

**one-singbox 是一款面向 Linux 服务器的 sing-box 一键安装与终端管理工具。**

首次安装自动创建 VLESS-REALITY 节点，无需自备域名。安装完成后，输入 `sb` 即可打开交互式管理面板，按照菜单提示完成节点创建、配置修改、端口转发及日常维护，无需手动编辑配置文件。

[安装教程](#教程) · [常用命令](#命令行) · [详细使用说明](https://github.com/ouones/one-singbox/blob/main/docs/usage.md) · [问题反馈](https://github.com/ouones/one-singbox/issues)

### 功能特色

| 功能 | 说明 |
| --- | --- |
| **交互式管理面板** | 通过数字菜单和输入提示完成各项操作，随时查看服务状态、节点数量及日志占用。 |
| **多协议节点管理** | 在同一台服务器上创建和管理多个不同协议的节点，独立设置端口、名称、备注及连接参数。 |
| **REALITY SNI 测速优选** | 根据服务器所在地区筛选候选域名，按握手延迟排序，并通过四重体检提示潜在风险。 |
| **节点独立出站** | 为每个节点分别设置 IPv4 / IPv6 直连策略，或通过 SS、VLESS 分享链接配置上游代理。 |
| **TCP / UDP 端口转发** | 将本机端口的流量转发至指定的远端地址和端口，可独立管理多条转发规则。 |
| **节点分享** | 提供分享链接与二维码，支持根据终端尺寸调整二维码展示，也可通过浏览器查看。 |
| **日常维护** | 管理服务运行状态、更新脚本与内核、限制日志容量，以及按需启用屏蔽回国流量等功能。 |

### 支持协议

| 协议 | 支持的配置 |
| --- | --- |
| **VLESS** | VLESS-REALITY<br>VLESS-HTTP2-REALITY<br>VLESS-WS-TLS<br>VLESS-HTTP2-TLS<br>VLESS-HTTPUpgrade-TLS |
| **Shadowsocks** | AEAD<br>Shadowsocks 2022 |
| **Trojan** | Trojan<br>Trojan-WS-TLS<br>Trojan-HTTP2-TLS<br>Trojan-HTTPUpgrade-TLS |
| **VMess** | VMess-TCP<br>VMess-WS<br>VMess-HTTP<br>VMess-QUIC<br>VMess-WS-TLS<br>VMess-HTTP2-TLS<br>VMess-HTTPUpgrade-TLS |
| **Snell** | Snell v6<br>Snell v5 |
| **AnyTLS** | AnyTLS |
| **TUIC** | TUIC |
| **Hysteria2** | Hysteria2 |
| **SOCKS5** | SOCKS5 |

**Shadowsocks 支持的加密方式**

| 类型 | 加密方式 |
| --- | --- |
| AEAD | `aes-128-gcm`<br>`aes-256-gcm`<br>`chacha20-ietf-poly1305`<br>`xchacha20-ietf-poly1305` |
| Shadowsocks 2022 | `2022-blake3-aes-128-gcm`<br>`2022-blake3-aes-256-gcm`<br>`2022-blake3-chacha20-poly1305` |

> 带有 `-TLS` 后缀的节点需要自行配置域名解析、TLS 证书及外部前置服务。具体配置要求请查看[详细使用说明](https://github.com/ouones/one-singbox/blob/main/docs/usage.md)。

## 可靠性与维护

### 配置校验与故障恢复

- **配置校验**　修改节点及出站配置时，自动调用 sing-box 内核校验配置，校验通过后再应用变更。
- **故障恢复**　节点配置变更导致服务重启失败时，自动尝试恢复原有配置与服务，并报告恢复结果。
- **操作隔离**　查看节点、修改备注等操作无需重启服务，不影响现有连接。

### 版本更新

- **独立更新**　支持分别更新 one-singbox 管理脚本与 sing-box 内核，也可指定版本进行安装。
- **配置迁移**　更新时自动处理旧版配置的兼容性迁移，迁移失败时提供修复提示。
- **重启保护**　内核更新后若配置校验失败，将阻止服务重启，避免直接加载异常配置。

### 资源管理

- **低内存优化**　根据服务器物理内存及容器内存限制，自动为 sing-box 设置内存软限制，降低低配 VPS 因内存不足导致服务退出的风险。
- **日志容量管理**　自动监控日志占用，默认上限为 200 MB，支持通过管理面板自定义容量，避免日志长期累积占用过多磁盘空间。
- **服务托管**　支持 systemd 和 OpenRC，提供服务启停、重启及运行状态查看。

### 自动化测试

项目通过 GitHub Actions 在代码合入及版本发布流程中执行自动化检查。

- **静态检查**　检查脚本语法、ShellCheck 规范及交互输入等问题。
- **回归测试**　覆盖节点管理、配置变更、出站策略、端口转发、版本更新及异常恢复等功能。
- **发布检查**　自动化检查通过后才会进入新版本发布流程。

## 教程

### 安装条件

| 项目 | 要求 |
| --- | --- |
| 操作系统 | Linux |
| CPU 架构 | amd64 / x86_64、arm64 / aarch64 |
| 服务管理 | systemd 或 OpenRC |
| 包管理器 | apt-get、yum、zypper 或 apk |
| 运行环境 | Bash、wget |
| 用户权限 | root |
| 网络环境 | 能够访问 GitHub、下载相关依赖并通过 Cloudflare（1.1.1.1）获取服务器公网 IP |

> one-singbox 最低支持 sing-box 内核 **1.14.0**。首次安装会自动下载内核，无需提前安装。

### 一键安装

使用 root 用户登录服务器，在 Bash 中执行以下命令。

```bash
bash <(wget -qO- -o- https://github.com/ouones/one-singbox/raw/main/install.sh)
```

安装脚本将自动完成依赖安装、内核下载、系统服务配置，并创建一个 **VLESS-REALITY** 节点，无需自备域名和证书。

### 连接第一个节点

安装完成后，终端会显示自动创建的节点信息。

1. 在服务器防火墙和云服务商安全组中放行该节点使用的 TCP 端口。
2. 复制分享链接或扫描二维码，导入支持 VLESS-REALITY 的客户端。
3. 在客户端选择该节点并连接，实际访问网站验证连通性。

如果终端窗口过小，二维码可能会自动收起，可根据提示通过浏览器查看，或直接复制分享链接。

> 服务运行正常仅代表 sing-box 已启动，实际连接仍取决于服务器网络、防火墙及客户端配置。

### 交互式管理面板

安装完成后，随时在终端输入以下命令打开管理面板。

```bash
sb
```

面板首页会显示服务运行状态、系统环境、节点数量及日志占用等信息。

| 菜单 | 功能 |
| --- | --- |
| `1` 节点管理 | 添加、修改、查看和删除节点 |
| `2` 端口转发 | 创建、查看和管理端口转发规则 |
| `3` 内核服务 | 管理 sing-box 服务及查看运行状态 |
| `4` 软件更新 | 更新管理脚本与 sing-box 内核 |
| `5` 系统工具 | SNI 测速优选、屏蔽回国流量、日志管理等 |
| `6` 帮助与反馈 | 查看使用帮助及问题反馈入口 |
| `7` 卸载 | 卸载 one-singbox |

输入对应的数字并按回车即可进入相应功能，后续根据面板提示操作。菜单中输入 `0` 可返回上一级或退出面板。

### 添加与管理节点

同一台服务器可以同时运行多个不同协议的节点。

**添加节点**

进入 **节点管理 → 添加节点**，选择需要的协议，根据提示填写配置参数。

以 VLESS-REALITY 为例：

1. **监听端口**　手动指定端口，或直接回车自动分配。
2. **节点名称**　自定义节点名称，或直接回车自动生成。
3. **节点备注**　填写方便自己识别的备注，也可以跳过。
4. **SNI 选择**　选择自动测速优选、手动输入域名或使用默认域名。
5. **获取节点**　创建完成后，复制分享链接或查看二维码。

不同协议所需的配置参数有所差异，以面板实际提示为准。创建后请根据协议放行对应的 TCP 或 UDP 端口。

**管理已有节点**

| 操作 | 面板路径 |
| --- | --- |
| 查看节点信息与分享链接 | 节点管理 → 查看节点 |
| 修改节点参数 | 节点管理 → 修改节点 |
| 更改节点出站方式 | 节点管理 → 修改节点 → 更改节点出站方式 |
| 删除节点 | 节点管理 → 删除节点 |

### 进阶使用

| 功能 | 使用场景 |
| --- | --- |
| [节点独立出站](https://github.com/ouones/one-singbox/blob/main/docs/usage.md#节点出站) | 为不同节点分别配置 IPv4、IPv6 或上游代理出站 |
| [端口转发](https://github.com/ouones/one-singbox/blob/main/docs/usage.md#端口转发) | 将本机 TCP / UDP 端口转发至其他服务器 |
| [域名与外部前置](https://github.com/ouones/one-singbox/blob/main/docs/usage.md#外部前置与节点监听) | 使用自有域名、TLS 证书及外部前置服务 |
| [二维码与分享](https://github.com/ouones/one-singbox/blob/main/docs/usage.md#二维码与分享) | 查看分享链接及通过浏览器获取二维码 |
| [日志管理](https://github.com/ouones/one-singbox/blob/main/docs/usage.md#日志与容量限制) | 查看日志及调整日志容量上限 |
| [服务与更新](https://github.com/ouones/one-singbox/blob/main/docs/usage.md#服务与更新) | 管理服务、更新脚本与内核 |

> 端口转发不提供内置认证，使用前请通过防火墙或网络 ACL 限制访问来源。

更多配置方法及注意事项请参阅[详细使用说明](https://github.com/ouones/one-singbox/blob/main/docs/usage.md)。

## 命令行

输入 `sb` 即可打开交互式管理面板。熟悉操作后，也可以通过以下快捷命令直接执行常用任务。

### 常用命令

| 命令 | 功能 |
| --- | --- |
| `sb` | 打开管理面板 |
| `sb add` | 添加节点 |
| `sb info` | 查看节点信息 |
| `sb change` | 修改节点 |
| `sb url` | 获取节点分享链接 |
| `sb qr` | 查看节点二维码 |
| `sb relay list` | 查看端口转发列表 |
| `sb sni-check` | SNI 测速优选与四重体检 |
| `sb log` | 查看运行日志 |
| `sb version` | 查看当前版本 |
| `sb help` | 查看命令帮助 |

### 服务管理

| 命令 | 功能 |
| --- | --- |
| `sb status` | 查看服务状态 |
| `sb start` | 启动服务 |
| `sb stop` | 停止服务 |
| `sb restart` | 重启服务 |
| `sb update sh` | 更新管理脚本 |
| `sb update core` | 更新 sing-box 内核 |

更多命令、参数及使用示例请参阅[详细使用说明](https://github.com/ouones/one-singbox/blob/main/docs/usage.md)。

## 致谢

特别感谢 [233boy/sing-box](https://github.com/233boy/sing-box) 项目。

one-singbox 最初基于该项目复刻，并在此基础上结合自身使用需求，持续进行功能扩展、交互优化与独立维护。

同时感谢以下开源项目提供的支持。

| 项目 | 说明 |
| --- | --- |
| [SagerNet/sing-box](https://github.com/SagerNet/sing-box) | 代理与网络转发内核 |
| [libqrencode](https://github.com/fukuchi/libqrencode) | 终端二维码生成工具 |

### 问题反馈

如果在使用过程中遇到问题，或有功能建议，欢迎在 [GitHub Issues](https://github.com/ouones/one-singbox/issues) 中反馈。

反馈问题时，请尽量提供以下信息：

- 操作系统及 CPU 架构
- one-singbox 脚本版本与 sing-box 内核版本
- 问题描述及复现步骤
- 相关错误信息或终端截图

> 请在提交前隐去服务器 IP、密码、密钥、UUID、节点分享链接及二维码等敏感信息。

### 开源许可

本项目采用 [GNU General Public License v3.0](https://github.com/ouones/one-singbox/blob/main/LICENSE) 开源许可协议。
