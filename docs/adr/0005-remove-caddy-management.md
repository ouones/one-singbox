# 0005: 移除 Caddy 托管与自动配置 TLS，域名节点改为用户自配外部前置

one-singbox 彻底移除对 Caddy 的全生命周期管理（安装、更新、启停、配置生成与修复、卸载清理、状态探测）以及添加节点时的自动配置 TLS 流程；保留域名节点的外部前置形态，由用户自行配置 Caddy、证书与域名解析，脚本只负责节点与分享信息。

## Considered Options

- **Caddy 托管：继续完善自动 TLS vs 彻底移除**
  - 弃用继续完善：要让自动 TLS 达到可交付的稳健程度，需要补齐跨服务事务（节点与 Caddy 配置一致性）、证书缓存清理、同域名同路径冲突校验、真实 Caddy 集成测试等一系列工作，维护成本高而用户收益有限。
  - 选择彻底移除：Caddy 属于用户可自行选择与配置的外部前置，one-singbox 不再承担 Web 服务器安装、配置与运维职责。
- **域名节点形态：保留外部前置 vs 彻底删除域名概念**
  - 选择保留外部前置：用户仍普遍使用 Caddy 等前置终止 TLS。节点保留域名语义（仅监听 `127.0.0.1`、分享链接使用域名与 443 端口），但脚本不再生成、修改或删除任何 Caddy 配置，也不校验 DNS 解析。
  - 弃用彻底删除域名概念：会让已有域名节点失去脚本支持，且与“用户自己配置 Caddy”的部署方式冲突。
- **被删除命令：保留兼容别名或迁移提示 vs 彻底移除**
  - 选择彻底移除：`install-caddy`、`fix-caddyfile`、`update caddy`、`start|stop|restart caddy`、`web`、`host-test`、`no-auto-tls` 等命令不再保留占位实现，按未知命令处理（沿用 2026-12 `import` 退役约定）。
- **历史资产：原样保留 vs 升级时迁移或清理**
  - 选择原样保留：已有域名节点 JSON 与 `/etc/caddy` 下的配置原样保留，脚本只读不写；卸载不再涉及 Caddy，避免误删用户资产。

## Consequences

- 删除 `src/caddy.sh`、Caddy 下载与服务文件生成、启动探测、卸载清理分支，以及更新菜单、状态/版本/关于展示中的 Caddy 内容。
- 域名节点的分享链接固定使用 443 端口；`change port` 修改的是节点内部监听端口，用户需自行同步前置 upstream；`host` 仍可修改节点域名，但不再读写 Caddy 配置。
- 查看带域名的节点时展示“外部前置”提示；AnyTLS 只保留自签证书/IP 直连路径，域名 ACME 路径随 Caddy 托管一并删除。
- `GLOSSARY.md` 新增“外部前置 (external-frontend)”，并退役“自动 TLS / no-auto-tls”表述；README、`docs/usage.md`、`sb help` 与 skills 参考文档同步移除 Caddy 托管说明。
