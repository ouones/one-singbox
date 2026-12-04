# 0003: REALITY SNI 测速优选与四重体检架构决策

在保持 one-singbox 零 Python 依赖与全发行版兼容的前提下，采用纯 Bash + `openssl s_client` + `wget`/`jq` 实现 REALITY SNI 并发测速与分层体检；将定位源合并为主备双源并按区域合并去重候选池，同时保持命令行显式传参的零网络探测契约。

## Context

原有 REALITY SNI 自动选择仅查询 `my.ippure.com/v1/info`，命中少量地区表后用 `shuf` 随机抽取 1 个域名，存在以下不足：
1. 不校验目标域名当前的 `TLSv1.3 + h2` 状态、握手延迟与公共 CDN / 云边缘（含 Cloudflare、AWS CloudFront 等）及中国境内 CDN 风险。
2. 地区覆盖窄（仅 DE、SG、HK 与 US 两城），其余落入含潜在国内 CDN 风险的静态后备池。
3. 缺少独立的只读测速与自定义域名体检入口。

参考方案（`CatEacc/vps-singbox-runbook`）通过 Python 实现了 9 大地区本土池测速与 Globalping 四重复检，但强依赖 `python3` 与 Debian/Ubuntu 环境，且与 one-singbox 的非交互自动化场景存在耗时冲突。

## Considered Options

- **运行时实现：纯 Shell + `openssl`/`wget`/`jq` vs 引入 `python3` 依赖**
  - 选择纯 Shell 实现：one-singbox 面向精简 Linux 与 Alpine（OpenRC），零 Python 依赖是既定基线；通过受控后台子进程与 `openssl s_client` 即可实现并发 TLS 1.3 + ALPN `h2` 握手测速，避免增加重依赖和内存开销。
- **探测深度：全路径四重体检 vs 分层执行（本地快筛 + 四重体检）**
  - 选择分层执行：第三方大陆探针（`api.globalping.io`）轮询需 3–12 秒且存在限流/不可用风险。候选池建榜与非交互自动路径（首次安装、`sb add reality`、`sb gen reality`、`sb sni <节点> auto`）仅执行 **SNI 本地快筛**（TLSv1.3 + `h2` + RTT + 非公共 CDN / 云边缘），确保自动化快速稳定；交互选定/手动输入域名后以及独立只读入口 `sb sni-check [domain]` 执行完整 **SNI 四重体检**，外部探针异常时降级提示“国内探针暂跳过”而不阻断流程。
- **定位源与域名池：单源替换 vs 主备双源 + 同区合并去重**
  - 选择主备双源合并：保留 `my.ippure.com/v1/info` 为主定位源（保留 US 城市细化），`ipinfo.io/country` 为失败回退；将现有区域域名与 9 大地区本土站按同区合并去重（US 的 San Jose / Los Angeles 亦并入 US 国家池避免单点失效），并改用纯海外、非公共 CDN / 云边缘的全球兜底池。
- **非交互择优优先级与显式传参边界**
  - 非交互自动选择遵循“本土池合格最低 RTT → 全球兜底池合格最低 RTT → 静态合并池随机回退”，确保离线或受限网络不阻断节点创建。
  - 命令行显式指定域名（如 `sb add reality 443 <uuid> example.com`、`sb sni <节点> example.com`）保持零外部网络请求，尊重自动化脚本契约。

## Consequences

- `src/node.sh` 或独立模块 `src/sni.sh` 需处理不同版本 `openssl s_client` 的输出差异（含 `-alpn h2` 与超时控制），且所有网络请求必须清理代理环境变量并附带明确超时。
- `tests-reality-sni.sh` 需同步更新以覆盖双定位源回退、同区合并去重、本地快筛择优、全失败静态回退以及显式传参零请求契约。
- `sb sni-check [domain]` 与系统工具菜单新增只读入口，与现有修改节点 SNI 的 `sb sni [name] [domain | auto]` 职责清晰分离。

## Addendum: 档位 C 公共 CDN / 云边缘拦截与静态池刷新（#143，2026-12-04）

- **运行时判定扩展**：复用既有无重定向 HTTPS HEAD 探测的同一份响应头，将原先仅识别 Cloudflare 的规则扩展为高置信度识别 Cloudflare、AWS CloudFront / AWS 边缘托管、Fastly、Akamai、Azure Front Door / Edge、Google Cloud CDN / GFE、Sucuri、Imperva / Incapsula、Netlify、Vercel 与 BunnyCDN。仅匹配平台专属响应头，不查询 ASN/IP 库，也不误判自建 Varnish / nginx / Apache / LiteSpeed 或通用 `X-Cache`。
- **筛选契约升级**：**SNI 本地快筛** 直接剔除命中任一平台的候选，不进入测速排行和非交互自动选择；**SNI 四重体检** 第 2 项统一为“非公共 CDN / 云边缘”，命中时在风险项中给出具体平台名称并返回非零。
- **候选池刷新**：移除实测命中公共 CDN / 云边缘或无响应的 18 个旧域名（16 个公共 CDN / 云边缘 + 2 个 HEAD 无响应），补入经公网实测合格的纯源站域名；全球兜底池保留 5 个候选，“快速免测默认”仍为 `www.kit.edu`。
- **验收记录**：2026-12-04 使用最终 `src/sni.sh` 对 13 个地区池与全球兜底池执行全量实测，70 个去重域名全部通过本地快筛（各池 100%），默认域名 `www.kit.edu` 连续 5 次通过 TLSv1.3 + ALPN `h2` + 非公共 CDN / 云边缘检查，探测全程 stderr 为空。

## Addendum: 欧洲核心拆分（DE/NL/GB/EU）、235 静态池扩容与抽样快筛（2026-12-04）

- **欧洲地区拆分**：在 `sni_region_for_country` 中将 `NL` 从 `eu` 拆出为独立地区 `nl`，形成德国（`de`）、荷兰（`nl`）、英国（`gb`）三大欧洲核心机房池与其余 29 国共用的 `eu` 池；`de`、`nl`、`gb` 均通过合并 `_sni_pool_eu` 作为次级补充并保持顺序去重。
- **静态池扩容**：将 14 个静态池从 70 个扩充至 **235 个去重域名**（德/荷/英/美通用/日各 20 个，美洛杉矶/美圣何塞/港/新/台/韩/加/欧/全球各 15 个），全部经 `src/sni.sh` 真实本地快筛逐一实测通过（235/235，stderr 为空），快速免测默认域名仍为 `www.kit.edu`。
- **抽样探测与失败补抽**：引入纯 Bash Fisher-Yates 抽样（`_sni_screen_pool_sampled`），默认本地池首轮抽样 10 个、全球兜底池抽样 4 个，兼顾低耗时与节点多样性；若首轮抽样全部未命中，自动对剩余未抽候选补测兜底。
