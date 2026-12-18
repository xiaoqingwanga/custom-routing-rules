# custom-routing-rules

[![Rules](https://github.com/xiaoqingwanga/custom-routing-rules/actions/workflows/rules.yml/badge.svg)](https://github.com/xiaoqingwanga/custom-routing-rules/actions/workflows/rules.yml)

这里维护公开的域名、地区归属和通信网关。客户端决定规则顺序、出口、DNS 和时段。禁止提交订阅、凭据、用户信息和私有网络配置。

## 修改与发布

只编辑 `rules/` 下的源数据。Ruby 2.6 及以上，使用标准库。

```sh
ruby scripts/build.rb
ruby scripts/validate.rb
ruby tests/rules_test.rb
git diff --stat
```

复核源数据和生成差异，将源与两种产物一起提交并推送到 main。新增或移除文件前要核对消费者的引用。已有路径由客户端按刷新周期拉取。生成器不会自动删除旧文件，校验会指出残留产物。

| 源文件 | 内容 | 公开文件名（不含扩展名） |
|---|---|---|
| `rules/policy/*.yaml` | 拒绝、定时、直连、指定代理、大流量 | `reject`、`scheduled`、`direct`、`web`、`bulk` |
| `rules/geo/xx.yaml` | 区域网站与显式优先例外 | `geo-xx-sites`、有优先例外时生成 `geo-xx-priority` |
| `rules/wfc/xx.yaml` | 按运营商维护网关和网段 | `wfc-xx`、`wfc-xx-ip` |
| `rules/service/apple-location.yaml` | Apple 定位 | `apple-location` |

`clash/<名称>.yaml` 的五类 policy 使用 domain 行为，其余原路径保持 classical。地区网站、优先例外、WFC 域名和 Apple 定位额外生成 `clash/<名称>-domain.yaml`，新客户端的 DNS 与路由共用此文件并设置 `behavior: domain`。精确主机保留原名，后缀使用 `+.`，IP 继续使用原路径与 `no-resolve`。切换格式时同时更换缓存路径。对应 `sing-box/<名称>.json` 使用 source 格式。兼容路径 `custom-reject`、`scheduled-block`、`custom-direct`、`custom-proxy`、`heavy-proxy` 继续输出相同规则。`geo-xx` 包含地区网站、优先例外与 WFC 域名，`geo-xx-ip` 与 `wfc-xx-ip` 相同。新消费者应选择拆分版，避免重复加载。

## 匹配语义

- `domain` 只匹配完整主机名。共享 CDN 和精确下载主机使用该字段。
- `suffix` 匹配该域及子域。地区源的 `priority_suffix` 只用于必须早于通用国家规则的后缀，DNS 和路由同时前移。首次创建或移除地区优先桶需同步消费者。
- WFC 源的 `operators` 按 `name` 分组，使用 `domain`、`suffix` 或 `cidr`。网站放回地区源。CIDR 必须是规范网络地址，只用于路由，禁止用于 DNS。避免用全局 UDP 500/4500 匹配所有 IKE。
- 重复键、重复规则、跨策略冲突、错误 CIDR、混合域名与 IP、双格式差异或生成漂移会使 CI 失败。相同地区内的父域与子域覆盖会提示复核。保留具体运营商网关以便检查解析，尤其是网站父域不能替代独立 WFC 桶中的网关。

## 巡检

`ruby scripts/review.rb` 只读检查公开 DNS 与日本上游。GitHub Actions 对推送和 PR 做离线校验，周二与手动触发时额外运行联网巡检。告警需人工复核，不自动修改规则。

- 日本按 [MetaCubeX geosite](https://github.com/MetaCubeX/meta-rules-dat/tree/meta/geo/geosite) 的 pixiv、dmm、niconico、abema、tver、dlsite、unext 对照。保留 jp、syosetu.com，避免导入广告或整个共享 CDN。
- 每季度或换卡后对照 [HenryChiao WFC](https://github.com/HenryChiao/the_clash_ruleset/tree/main/The_Location_rule-set/Wi-Fi_Calling_rule-set)、[Netify](https://www.netify.ai/resources/mobile-gateways) 和实际 SIM 记录，核对运营商、ePDG 的公网 A 和对应路由范围。使用多个解析器复查变化。无 A 可能与地区有关，不能据此删除网关。MCC 230 的旧映射保留，待用卡验证。
- `wfc-reviews.tsv` 仅记录实际复核日期、文件路径和 SHA256，以制表符分隔。文件内容更新后旧签名自动失效，不通过重新生成来续期。
- 对照 [Apple 101555](https://support.apple.com/en-us/101555)、[Lancache](https://github.com/uklans/cache-domains) 和 [Steam 域名表](https://github.com/v2fly/domain-list-community/blob/master/data/steam) 审查下载域名。验证商店、账号、支付与社区仍保留各自的分流，避免扩大到整站。
