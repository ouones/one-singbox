# 0006: 移除「关于」「配置 DNS」「启用 BBR」

one-singbox 移除面板的「关于」页、系统工具里的「配置 DNS」和「启用 BBR」，以及对应的 `sb dns`、`sb bbr` 子命令与 `src/dns.sh`、`src/bbr.sh` 模块，让脚本只保留节点、端口转发、内核服务、更新、日志上限、屏蔽回国、SNI 体检与重装这些能力。

## Considered Options

- **保留面板入口并继续维护 vs 彻底移除**
  - 弃用继续维护：DNS 设置与 BBR 开启属于低频的系统级调整，用户可以直接编辑 `/etc/sing-box/config.json` 与 `/etc/sysctl.conf`；「关于」页展示的版本、源码与反馈链接已分别出现在主菜单和「帮助与反馈」中，维护成本大于收益。
  - 选择彻底移除：删除入口、子命令、模块与对应测试，不保留兼容别名或占位实现，`sb dns` 与 `sb bbr` 按未知命令处理。
- **已有用户资产：自动回滚 vs 原样保留**
  - 选择原样保留：已有 DNS 配置仍在 `config.json`，已写入的 BBR 参数仍在 `/etc/sysctl.conf`，脚本只不再提供修改入口，避免误改用户现有配置。

## Consequences

- 主菜单从 8 项变为 7 项，卸载编号由 8 变为 7；系统工具菜单从 6 项变为 4 项，后续条目编号前移。
- 删除 `src/dns.sh`、`src/bbr.sh`、`about()`、帮助文本中的 `dns` 与 `bbr` 行，以及 `init.sh` 与 `core.sh` 中对应的子命令分发。
- 相关测试用例同步删除或更新菜单编号，`docs/usage.md` 与技能命令矩阵同步更新。
