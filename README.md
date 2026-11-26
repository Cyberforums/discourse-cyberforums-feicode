# discourse-cyberforums-feicode

赛博论坛（Discourse `2026.11`）与 FeiCode（菲码源库 / Forgejo）深度集成插件，提供三层协同能力：

1. **Layer 1 — FeiCode 富卡片 Onebox**：支持公开仓库、Issue、PR、Release（自动改写为 `downloads.feicode.com` 加速下载链接）与代码片段（支持 `#L<start>-L<end>` 行号定位）。短超时直连、5 分钟缓存、私有仓与异常优雅降级。
2. **Layer 2 & 3 — Forgejo Webhook 实时闭环**（`POST /cyberforums-feicode/webhook`）：
   - 严格 `HMAC-SHA256` 常量时间验签（`X-Forgejo-Signature` / `X-Hub-Signature-256`）。
   - `release`（`published`，自动跳过 `draft` / `prerelease`）：按仓库映射发布零 Emoji 中文版本公告，附 `changelog` 标签、`downloads.feicode.com` 国内加速产物链接，并基于 `TopicCustomField`（`feicode_release_key`）幂等去重。
   - `issues`（`closed`）与 `pull_request`（`closed` 且 `merged=true`）：从标题与正文自动提取 `https://meta.cyberforums.com/t/.../<id>` 或 `cyberforums#<id>`，移除冲突状态标签并切换为 `status-resolved`，联动 `Boards::TopicSync.sync_topic`，自动发中文回帖并可按配置关帖释放投票额度。
3. **Layer 2B — 论坛到 FeiCode 自动建 Issue**：监听 `topic_tags_changed`，公开话题打上 `sync-to-feicode` 标签后按分类默认仓库在 FeiCode 创建带反向溯源链接的 Issue，并记录 `feicode_issue_url` 防重。

## 安全与红线

- 私有分类 `3`（Manager）、`23`（VM 协作）、`56`（神兽）以及任何 `read_restricted` 分类与私信永不写入、永不暴露。
- 公开 Onebox 请求绝不携带 `cyberforums_feicode_api_token`，且严格校验 HTTPS 目标域，杜绝 SSRF 与私有仓泄露。
- 所有密钥项均设为 `secret: true`，不进日志与代码仓库。
- 全站零 Emoji、零模板内联 `<style>`、中文 `400` 字重。

## 站点配置（SiteSettings）

| 配置项 | 类型 | 默认值 | 说明 |
| --- | --- | --- | --- |
| `cyberforums_feicode_enabled` | bool | `false` | 插件总开关 |
| `cyberforums_feicode_base_url` | string | `https://feicode.com` | FeiCode 根地址（仅 HTTPS） |
| `cyberforums_feicode_downloads_base_url` | string | `https://downloads.feicode.com` | 发布产物加速下载域名 |
| `cyberforums_feicode_webhook_secret` | secret | `""` | Webhook HMAC-SHA256 密钥 |
| `cyberforums_feicode_api_token` | secret | `""` | FeiCode API 令牌（仅建 Issue） |
| `cyberforums_feicode_sync_tag` | string | `sync-to-feicode` | 论坛触发同步建 Issue 的标签 |
| `cyberforums_feicode_repo_map_json` | textarea | `"{}"` | `repos` 与 `category_default_repos` 双向映射 JSON |
| `cyberforums_feicode_auto_close_on_resolve` | bool | `false` | 回流解决后是否自动关闭话题 |
| `cyberforums_feicode_onebox_enabled` | bool | `true` | 富卡片 Onebox 开关 |

## 本地校验

```bash
find . -name '*.rb' -exec ruby -c {} +
ruby test/feicode_plugin_test.rb
```
