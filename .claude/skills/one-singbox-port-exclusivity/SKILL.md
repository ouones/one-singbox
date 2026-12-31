---
name: one-singbox-port-exclusivity
description: 验证 one-singbox 已保存配置的端口互斥不变量（节点与端口转发共用端口空间）。修改节点新增/改端口、端口转发、配置生命周期或端口校验逻辑后使用：在隔离临时目录中穷举有界操作序列，检查是否出现同端口同传输协议的已保存配置冲突。
---

# 端口互斥不变量验证

## 性质与危害（先读这两句）

- **性质**：已保存的配置文件中，任意两个入站（代理节点或端口转发）不得在监听端口相同且传输协议重叠（同为 TCP 或同为 UDP）时同时存在。
- **危害**：端口冲突的配置一旦被保存，sing-box 重启时至少一个入站无法绑定端口，可能导致服务启动失败，所有代理节点与端口转发一起中断；而 `sing-box check` 不拒绝跨文件的重复 `listen_port`（已用 sing-box 1.14.10 实测）。

## 工具选择与原因

Bash 没有可直接运行的形式化验证器，本机也未安装 TLA+ / Z3 等工具；按 `create-formal-verification-skill` 的要求，不手写函数模型，而是用生成输入驱动**真实代码**：检查脚本在隔离临时目录中调用真实的高层入口（`main add ...`、`main relay add ...`、`main change ... port ...`），对状态空间做有界穷举（BFS），并在每次状态转移后检查不变量。

工具只需仓库已有依赖：`bash`、`jq`、`awk`。检查不需要 root，也不会读写 `/etc/sing-box` 或线上服务。

## 运行

在仓库根目录执行：

```bash
bash .claude/skills/one-singbox-port-exclusivity/check.sh
```

- 退出码 `0`：在声明范围内性质成立。
- 退出码 `1`：发现冲突，输出反例操作序列。
- 退出码 `2`：环境或仓库路径错误。

可用 `MAX_DEPTH=4` 加深序列长度（更慢）；默认深度 3、端口 `10001 10002`，当前仓库约 7–12 秒完成。脚本第一个参数可覆盖仓库根目录。

## 范围与假设（检查通过只覆盖以下范围）

- **操作字母表**：`add ss <port>`、`add snell <port>`、`relay add <port>`、`change <节点文件> port <port>`；不包含删除、交互菜单、改协议/改 host/改 path、端口转发删除。
- **端口集合**：`10001`、`10002`；从空配置开始，穷举长度 ≤ 3 的所有可达状态转移。
- **服务停止假设**：`node_port_used` 与 `is_port_used` 被替身成“无活动监听”，模拟服务停止（或活动监听检查看不到已保存配置）的场景；`manage_restart_checked` 与 `systemctl restart` 恒成功；`sleep` 缩短。
- **内核校验假设**：假 `sing-box check` 恒通过。真实 sing-box 1.14.10 确实接受跨文件重复 `listen_port`（已实测 `check -c config.json -C conf/` 返回 0），因此该假设不会掩盖本范围内的冲突。
- **传输重叠判定**：脚本中的 `listens_tcp` / `listens_udp` 与 `src/node.sh` 的 `config_port_used` 保持同一语义（`network`、`transport.type == "quic"`、hysteria/tuic 等）。
- **不覆盖**：并发进程竞态（`shared_config_lock` 争用）、真实内核运行期绑定、UDP-only 协议、IPv6/多监听地址差异、`sing-box check` 的其他拒绝规则。

## 当前状态与已知发现

**同步提交**：`928c20e5b9ab7164d9a8c417ef4d98fb86a4c611` + 未提交修复（`src/core.sh` 节点修改路径已保存端口扫描）；提交后请把同步提交前移到新 HEAD。

当前工作区检查**通过**：

```
PASS: saved-config port exclusivity holds in scope (128 transitions, 16 states, depth <= 3, ports 10001 10002)
```

已修复的历史反例（记录在此，防止回退）：

```
FAIL: saved configs conflict on port 10002 (Shadowsocks-10002.json vs snell-10002.json, tcp)
sequence: add ss 10001 (ok) -> add snell 10002 (ok) -> change Shadowsocks-10001.json port 10002 (ok)
```

用代码的话说：服务停止时，先保存 `Shadowsocks-10001.json` 与 `snell-10002.json`，再把 Shadowsocks 节点端口改为 `10002`，旧代码会返回成功并保存 `Shadowsocks-10002.json`，与 `snell-10002.json` 同为 TCP、同监听 `10002`。

根因与修复位置：

- 旧 `src/core.sh` 的 `create()` 以 `if [[ ! $is_change || ! $previous_config_file ]]` 为前提，节点修改会跳过 `config_port_used` 对已保存配置的扫描；`change()` 改端口分支只调用活动监听检查 `node_port_used`（且跳过端口 `443` 与 Snell）。
- 现在 `create()` 在获取公共配置锁后，对新增与修改都执行 `config_port_used "$port" "$previous_config_file" "$new_node_transport"`（修改时排除自身旧文件）；活动监听检查仍只用于新增节点，避免修改其他字段时把节点自身监听误判为冲突。回归测试：`tests-node-port-change-conflict.sh`。

## 覆盖记录（改动这些代码时须重新验证）

- `src/core.sh`：`create()`、`change()`、`add()`（端口校验与修改分发）
- `src/node.sh`：`config_port_used()`、`snell_config_port_used()`、`validate_snell()`、`is_test()`、`is_port_used()`、`_is_proto_port_used()`、`node_port_used()`
- `src/relay.sh`：`relay_add()`（锁内/锁外端口冲突检查）
- `src/route.sh`：`apply_node_config_lifecycle*()`、`prepare_node_config_lifecycle()`、`apply_node_config_lifecycle_files()`（候选校验与文件替换）

**同步提交推进规则**：只有当确认检查仍准确描述上述代码（通常是修改后重跑并通过，或只更新了已知发现且范围未变）时，才把上面的同步提交前移到新 HEAD。覆盖的代码在上次同步提交之后有改动而尚未确认时，先重跑检查并对照 diff 更新本技能。

## 如何区分真实 bug 与建模误差

- **真实 bug**：反例序列能通过真实 CLI 复现，临时目录中确实留下两个冲突的 JSON 配置，且真实 `sing-box check -c <config> -C <conf>` 不拒绝它们。当前已知发现满足这些条件。
- **建模误差**：冲突来自假 `sing-box check` 放过了真实内核会拒绝的配置（用 `/etc/sing-box/bin/sing-box check` 在临时目录实测确认），或来自替身掩盖了生产路径中必有的拦截（例如生产代码已在改端口前检查已保存配置）。此时应修正检查脚本或范围假设，而不是放宽不变量。
- **不要**为了让检查通过而删除冲突场景、缩小端口集合或弱化“同端口同传输协议互斥”的判定。

## 预期变更时如何更新验证

1. 先运行检查并查看反例与代码路径。
2. 若改动是有意的新行为（例如新增协议或新的端口校验入口），更新 `check.sh` 的操作字母表/端口集合或传输判定，并保持不变量不变。
3. 重跑检查；确认通过或仅剩已知发现后，把 `SKILL.md` 的同步提交更新到当前 HEAD，并同步更新“覆盖记录”和“当前状态与已知发现”。
4. 若检查脚本本身改动，按 `create-formal-verification-skill` 的证明要求，用临时破坏的代码副本确认它仍能抓到冲突，再撤销副本。

若改动没有重新跑本检查，后续可用 `/maintain-formal-verification-skill` 把验证重新对齐到代码。
