# one-singbox 术语

本项目对外文档使用的名称与术语。

## Language

**one-singbox**：
由 ouones 维护的 sing-box 安装与终端管理工具，提供交互式菜单和快捷命令，脚本名为 one-singbox。
_Avoid_：将项目称为 sing-box 内核，或使用容易被理解为 Web 后台的“管理面板”作为主要定位。

**sing-box 内核**：
由管理工具安装和管理的 sing-box 程序，与 one-singbox 管理脚本区分。

**one-singbox 管理脚本**：
提供 one-singbox 安装与终端管理功能的脚本，与 sing-box 内核区分。
_Avoid_：用 sing-box 内核、内核脚本指代本概念

**端口转发**：
将本机监听端口上的 TCP/UDP 流量转发到固定目标地址和端口的用户功能。
_Avoid_：端口中转（用户可见文案中）

**外部前置 (external-frontend)**：
由用户自行配置并维护的反向代理或 TLS 终止层（如 Caddy），将域名请求转发到仅监听 `127.0.0.1` 的代理节点；one-singbox 只生成节点与分享信息，不管理前置程序、证书、配置与域名解析。
_Avoid_：自动 TLS、Caddy 托管、no-auto-tls

**sb**：
one-singbox 的快捷命令入口，也是 README 操作示例优先采用的命令名。安装脚本将 `/usr/local/bin/sb` 和 `/usr/local/bin/sing-box` 链接到同一管理脚本入口。

**屏蔽回国流量 (block-cn)**：
仅作用于本机直连出站代理节点的服务端安全路由特性，通过官方规则集拦截中国大陆域名与 IP 及私网 IP（防 SSRF），同时排除海外大厂的官方 `@cn` 加速域名集；**节点默认出站**为代理出站的链式代理节点与**端口转发**不受其解析与拦截影响。
_Avoid_：国内分流、回国直连、国内黑名单

**节点默认出站 (node-default-outbound)**：
每个代理节点承载外网流量的基准出站方式。默认采用 IPv4 优先（无 IPv4 时自动使用 IPv6），用户亦可显式调整为 IPv6 优先、仅 IPv4/IPv6 或代理出站（SS/VLESS）。
_Avoid_：兜底路由、全局出站、系统默认直连

**备注 (note)**：
仅在 one-singbox 终端管理工具内可见的单行自由文本标注，适用于代理节点与端口转发，用于记录落地指向、人工配置改动或特征说明；与面向客户端分享链接的节点名称相互独立，不会写入分享链接、二维码或 Surge 配置。
_Avoid_：节点名称、标签、说明文字

**SNI 测速优选**：
面向 REALITY 握手目标域名的区域化筛选能力，按服务器归属地区合并本土域名池与全球兜底池后并发测量握手延迟并排序推荐。
_Avoid_：偷域名、随机抽域名、伪装站测速

**SNI 本地快筛**：
仅在服务器本机执行的轻量级 REALITY SNI 校验，验证 TLSv1.3、HTTP/2（ALPN `h2`）、握手延迟及非公共 CDN / 云边缘（含 Cloudflare、AWS CloudFront 等）特征，用于 **SNI 测速优选** 建榜与非交互自动选择。
_Avoid_：快速 ping、本地连通性测试

**SNI 四重体检**：
面向选定或自定义 REALITY SNI 域名的完整风险核验，涵盖 **SNI 本地快筛** 的协议与非公共 CDN / 云边缘（含 Cloudflare、AWS CloudFront 等）校验，并追加中国大陆探针直连可达性与无中国境内 CDN 核验。
_Avoid_：域名体检、防封检测、SNI 强校验
