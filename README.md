# discourse-cyberforums-feicode

赛博论坛（Discourse `2026.11`）与 FeiCode（菲码源库 / Forgejo）深度集成插件（`v0.2.0`），提供全链路研发协同与可观测能力：

1. **Layer 1 — FeiCode 富卡片 Onebox**：支持公开仓库、Issue、PR、Release（自动改写为 `downloads.feicode.com` 加速下载链接）与代码片段（支持 `#L<start>-L<end>` 行号定位）。短超时直连、5 分钟缓存、私有仓与异常优雅降级。
2. **板块顶部「关联仓库最新 Release 轻条」**：
   - 公开缓存接口 `GET /cyberforums-feicode/category-release/:category_id.json`（`Discourse.cache` 可配置 1–120 分钟缓存，自动跳过 `draft` / `prerelease` 并改写下载包到 `downloads.feicode.com`，附带最新 `changelog` 发版帖链接）；
   - 前端 Glimmer 组件挂载于 `before-list-area`，沿用 Brand Hub 柔和浅底无色条样式，自动适配深浅色主题与移动端。
3. **Layer 2 & 3 — Forgejo Webhook 实时闭环与双向标签流转**（`POST /cyberforums-feicode/webhook`）：
   - 严格 `HMAC-SHA256` 常量时间验签（`X-Forgejo-Signature` / `X-Hub-Signature-256`）。
   - `release`（`published`，自动跳过 `draft` / `prerelease`）：按仓库映射发布零 Emoji 中文版本公告，附 `changelog` 标签、`downloads.feicode.com` 国内加速产物链接，并基于 `TopicCustomField`（`feicode_release_key`）幂等去重。
   - `issues`（`labeled` / `unlabeled` / `reopened`）：按 `cyberforums_feicode_label_status_map_json` 幂等切换论坛帖 `TG#8` 状态标签并触发 `Boards::TopicSync.sync_topic`，严禁触碰私有分类或已 `status-resolved` 话题（除非显式重开）。
   - `issues`（`closed`）与 `pull_request`（`closed` 且 `merged=true`）：从标题、正文、关联 `pull_request` 描述与提交说明中提取全部去重的 `meta.cyberforums.com/t/.../<id>` 与 `cyberforums#<id>` 话题 ID，逐条校验公开非私有分类后幂等更新为 `status-resolved`、同步看板并回帖（每帖维护独立 `feicode_resolved_refs` 避免重复回复），可按配置关帖释放投票额度。
4. **Layer 2B — 论坛到 FeiCode 自动建 Issue**：监听 `topic_tags_changed`，公开话题打上 `sync-to-feicode` 标签后按分类默认仓库在 FeiCode 创建带反向溯源链接的 Issue，并记录 `feicode_issue_url` 防重。
5. **管理后台观测页 + Webhook 环形日志**（`/admin/plugins/cyberforums-feicode`）：
   - 基于 `PluginStore`（`webhook_logs_v1`）维护最近 50 条脱敏投递记录（耗时、状态、摘要，零密钥/零邮箱/零原始请求体）；
   - 提供 `GET /cyberforums-feicode/admin/status.json` 与 `POST /cyberforums-feicode/admin/test-repo.json`（仅限管理员且严格限制在白名单仓库内防 SSRF），一键检查已映射仓库接口连通性。

## 安全与红线

- 私有分类 `3`（Manager）、`23`（VM 协作）、`56`（神兽）以及任何 `read_restricted` 分类与私信永不写入、永不暴露。
- 公开 Onebox、板块 Release 条与后台连通性测试绝不携带 `cyberforums_feicode_api_token`，且严格校验 HTTPS 目标域与白名单，杜绝 SSRF 与私有仓泄露。
- 所有密钥项均设为 `secret: true`，接口仅返回配置状态布尔值，密钥与邮箱不进环形日志和代码仓库。
- 全站零 Emoji、零模板内联 `<style>`、中文 `400` 字重。

## 站点配置（SiteSettings）

| 配置项 | 类型 | 默认值 | 说明 |
| --- | --- | --- | --- |
| `cyberforums_feicode_enabled` | bool (client) | `false` | 插件总开关 |
| `cyberforums_feicode_base_url` | string | `https://feicode.com` | FeiCode 根地址（仅 HTTPS） |
| `cyberforums_feicode_downloads_base_url` | string | `https://downloads.feicode.com` | 发布产物加速下载域名 |
| `cyberforums_feicode_webhook_secret` | secret | `""` | Webhook HMAC-SHA256 密钥 |
| `cyberforums_feicode_api_token` | secret | `""` | FeiCode API 令牌（仅建 Issue） |
| `cyberforums_feicode_sync_tag` | string | `sync-to-feicode` | 论坛触发同步建 Issue 的标签 |
| `cyberforums_feicode_repo_map_json` | textarea | `"{}"` | `repos` 与 `category_default_repos` 双向映射 JSON |
| `cyberforums_feicode_auto_close_on_resolve` | bool | `false` | 回流解决后是否自动关闭话题 |
| `cyberforums_feicode_onebox_enabled` | bool | `true` | 富卡片 Onebox 开关 |
| `cyberforums_feicode_category_bar_enabled` | bool (client) | `true` | 板块顶部最新 Release 轻条开关 |
| `cyberforums_feicode_category_bar_cache_minutes` | int (1-120) | `10` | 板块最新 Release 缓存时长（分钟） |
| `cyberforums_feicode_label_status_map_json` | textarea | 见 `settings.yml` | Issue 标签到论坛 `TG#8` 状态标映射 JSON |

## 本地校验

```bash
find . -name '*.rb' -exec ruby -c {} +
ruby test/feicode_plugin_test.rb
```
