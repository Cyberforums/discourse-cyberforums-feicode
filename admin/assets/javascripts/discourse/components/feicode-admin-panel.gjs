import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { fn } from "@ember/helper";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import { ajax } from "discourse/lib/ajax";
import { i18n } from "discourse-i18n";

export default class FeicodeAdminPanel extends Component {
  @tracked refreshedStatus = null;
  @tracked refreshing = false;
  @tracked refreshError = null;
  @tracked testingRepo = null;
  @tracked testResults = {};

  get status() {
    return this.refreshedStatus || this.args.model || {};
  }

  get recentLogs() {
    return Array.isArray(this.status.recent_logs)
      ? this.status.recent_logs
      : [];
  }

  get repoRows() {
    const whitelisted = Array.isArray(this.status.whitelisted_repos)
      ? this.status.whitelisted_repos
      : [];
    const repoMap = this.status.repo_map || {};
    const defaultRepos = this.status.category_default_repos || {};

    const defaultByRepo = {};
    for (const [cid, repoName] of Object.entries(defaultRepos)) {
      if (typeof repoName === "string") {
        defaultByRepo[repoName.toLowerCase()] = cid;
      }
    }

    const categoryByRepo = {};
    for (const [repoName, cid] of Object.entries(repoMap)) {
      categoryByRepo[repoName.toLowerCase()] = cid;
    }

    return whitelisted.map((repo) => {
      const lower = repo.toLowerCase();
      const result = this.testResults[repo] || null;
      return {
        repo,
        categoryId: categoryByRepo[lower] || defaultByRepo[lower] || "-",
        isDefault: Boolean(defaultByRepo[lower]),
        isTesting: this.testingRepo === repo,
        result,
      };
    });
  }

  get labelMappings() {
    const map = this.status.label_status_map || {};
    return Object.entries(map).map(([label, statusTag]) => ({
      label,
      statusTag,
    }));
  }

  @action
  async refreshStatus() {
    if (this.refreshing) {
      return;
    }
    this.refreshing = true;
    this.refreshError = null;

    try {
      const data = await ajax("/cyberforums-feicode/admin/status.json");
      this.refreshedStatus = data;
    } catch {
      this.refreshError = i18n("cyberforums_feicode.admin.refresh_failed");
    } finally {
      this.refreshing = false;
    }
  }

  @action
  async testRepo(repo) {
    if (!repo || this.testingRepo) {
      return;
    }
    this.testingRepo = repo;

    try {
      const data = await ajax("/cyberforums-feicode/admin/test-repo.json", {
        type: "POST",
        data: { repo },
      });
      this.testResults = { ...this.testResults, [repo]: data };
    } catch {
      this.testResults = {
        ...this.testResults,
        [repo]: {
          ok: false,
          repo,
          latency_ms: 0,
          error: "request_failed",
        },
      };
    } finally {
      this.testingRepo = null;
    }
  }

  <template>
    <div class="cf-feicode-admin">
      <header class="cf-feicode-admin__header">
        <div class="cf-feicode-admin__title-group">
          <h2 class="cf-feicode-admin__title">
            {{i18n "cyberforums_feicode.admin.heading"}}
          </h2>
          {{#if this.status.version}}
            <span class="cf-feicode-admin__version">
              v{{this.status.version}}
            </span>
          {{/if}}
        </div>

        <button
          type="button"
          class="btn btn-default cf-feicode-admin__refresh"
          disabled={{this.refreshing}}
          {{on "click" this.refreshStatus}}
        >
          {{#if this.refreshing}}
            {{i18n "cyberforums_feicode.admin.refreshing"}}
          {{else}}
            {{i18n "cyberforums_feicode.admin.refresh"}}
          {{/if}}
        </button>
      </header>

      {{#if this.refreshError}}
        <div class="cf-feicode-admin__alert">{{this.refreshError}}</div>
      {{/if}}

      <section class="cf-feicode-admin__cards">
        <div class="cf-feicode-admin__card">
          <span class="cf-feicode-admin__card-label">
            {{i18n "cyberforums_feicode.admin.plugin_status"}}
          </span>
          <span
            class="cf-feicode-admin__pill {{if
              this.status.enabled
              'cf-feicode-admin__pill--ok'
              'cf-feicode-admin__pill--off'
            }}"
          >
            {{#if this.status.enabled}}
              {{i18n "cyberforums_feicode.admin.enabled"}}
            {{else}}
              {{i18n "cyberforums_feicode.admin.disabled"}}
            {{/if}}
          </span>
        </div>

        <div class="cf-feicode-admin__card">
          <span class="cf-feicode-admin__card-label">
            {{i18n "cyberforums_feicode.admin.onebox_status"}}
          </span>
          <span
            class="cf-feicode-admin__pill {{if
              this.status.onebox_enabled
              'cf-feicode-admin__pill--ok'
              'cf-feicode-admin__pill--off'
            }}"
          >
            {{#if this.status.onebox_enabled}}
              {{i18n "cyberforums_feicode.admin.enabled"}}
            {{else}}
              {{i18n "cyberforums_feicode.admin.disabled"}}
            {{/if}}
          </span>
        </div>

        <div class="cf-feicode-admin__card">
          <span class="cf-feicode-admin__card-label">
            {{i18n "cyberforums_feicode.admin.category_bar_status"}}
          </span>
          <span
            class="cf-feicode-admin__pill {{if
              this.status.category_bar_enabled
              'cf-feicode-admin__pill--ok'
              'cf-feicode-admin__pill--off'
            }}"
          >
            {{#if this.status.category_bar_enabled}}
              {{i18n "cyberforums_feicode.admin.enabled"}}
            {{else}}
              {{i18n "cyberforums_feicode.admin.disabled"}}
            {{/if}}
          </span>
        </div>

        <div class="cf-feicode-admin__card">
          <span class="cf-feicode-admin__card-label">
            {{i18n "cyberforums_feicode.admin.webhook_secret"}}
          </span>
          <span
            class="cf-feicode-admin__pill {{if
              this.status.webhook_secret_configured
              'cf-feicode-admin__pill--ok'
              'cf-feicode-admin__pill--warn'
            }}"
          >
            {{#if this.status.webhook_secret_configured}}
              {{i18n "cyberforums_feicode.admin.configured"}}
            {{else}}
              {{i18n "cyberforums_feicode.admin.not_configured"}}
            {{/if}}
          </span>
        </div>

        <div class="cf-feicode-admin__card">
          <span class="cf-feicode-admin__card-label">
            {{i18n "cyberforums_feicode.admin.api_token"}}
          </span>
          <span
            class="cf-feicode-admin__pill {{if
              this.status.api_token_configured
              'cf-feicode-admin__pill--ok'
              'cf-feicode-admin__pill--off'
            }}"
          >
            {{#if this.status.api_token_configured}}
              {{i18n "cyberforums_feicode.admin.configured"}}
            {{else}}
              {{i18n "cyberforums_feicode.admin.not_configured"}}
            {{/if}}
          </span>
        </div>

        <div class="cf-feicode-admin__card">
          <span class="cf-feicode-admin__card-label">
            {{i18n "cyberforums_feicode.admin.repo_count"}}
          </span>
          <span class="cf-feicode-admin__metric">
            {{this.status.repo_count}}
          </span>
        </div>
      </section>

      <section class="cf-feicode-admin__section">
        <h3 class="cf-feicode-admin__section-title">
          {{i18n "cyberforums_feicode.admin.repos_heading"}}
        </h3>

        {{#if this.repoRows.length}}
          <div class="cf-feicode-admin__table-wrap">
            <table class="cf-feicode-admin__table">
              <thead>
                <tr>
                  <th>{{i18n "cyberforums_feicode.admin.col_repo"}}</th>
                  <th>{{i18n "cyberforums_feicode.admin.col_category"}}</th>
                  <th>{{i18n "cyberforums_feicode.admin.col_probe_result"}}</th>
                  <th>{{i18n "cyberforums_feicode.admin.col_action"}}</th>
                </tr>
              </thead>
              <tbody>
                {{#each this.repoRows as |row|}}
                  <tr>
                    <td class="cf-feicode-admin__mono">{{row.repo}}</td>
                    <td>
                      #{{row.categoryId}}
                      {{#if row.isDefault}}
                        <span class="cf-feicode-admin__tag">
                          {{i18n "cyberforums_feicode.admin.default_repo"}}
                        </span>
                      {{/if}}
                    </td>
                    <td>
                      {{#if row.result}}
                        {{#if row.result.ok}}
                          <span
                            class="cf-feicode-admin__pill cf-feicode-admin__pill--ok"
                          >
                            OK
                          </span>
                          <span class="cf-feicode-admin__probe-meta">
                            {{row.result.latency_ms}}ms
                            {{#if row.result.latest_tag}}
                              /
                              {{row.result.latest_tag}}
                            {{/if}}
                            / Star
                            {{row.result.stars}}
                          </span>
                        {{else}}
                          <span
                            class="cf-feicode-admin__pill cf-feicode-admin__pill--warn"
                          >
                            {{row.result.error}}
                          </span>
                          <span class="cf-feicode-admin__probe-meta">
                            {{row.result.latency_ms}}ms
                          </span>
                        {{/if}}
                      {{else}}
                        <span class="cf-feicode-admin__muted">-</span>
                      {{/if}}
                    </td>
                    <td>
                      <button
                        type="button"
                        class="btn btn-small btn-default"
                        disabled={{row.isTesting}}
                        {{on "click" (fn this.testRepo row.repo)}}
                      >
                        {{#if row.isTesting}}
                          {{i18n "cyberforums_feicode.admin.testing"}}
                        {{else}}
                          {{i18n "cyberforums_feicode.admin.test_repo"}}
                        {{/if}}
                      </button>
                    </td>
                  </tr>
                {{/each}}
              </tbody>
            </table>
          </div>
        {{else}}
          <p class="cf-feicode-admin__empty">
            {{i18n "cyberforums_feicode.admin.no_repos"}}
          </p>
        {{/if}}
      </section>

      {{#if this.labelMappings.length}}
        <section class="cf-feicode-admin__section">
          <h3 class="cf-feicode-admin__section-title">
            {{i18n "cyberforums_feicode.admin.label_map_heading"}}
          </h3>
          <div class="cf-feicode-admin__label-list">
            {{#each this.labelMappings as |item|}}
              <span class="cf-feicode-admin__label-chip">
                <span class="cf-feicode-admin__mono">{{item.label}}</span>
                <span class="cf-feicode-admin__muted">-&gt;</span>
                <span class="cf-feicode-admin__mono">{{item.statusTag}}</span>
              </span>
            {{/each}}
          </div>
        </section>
      {{/if}}

      <section class="cf-feicode-admin__section">
        <h3 class="cf-feicode-admin__section-title">
          {{i18n "cyberforums_feicode.admin.logs_heading"}}
        </h3>

        {{#if this.recentLogs.length}}
          <div class="cf-feicode-admin__table-wrap">
            <table class="cf-feicode-admin__table">
              <thead>
                <tr>
                  <th>{{i18n "cyberforums_feicode.admin.col_time"}}</th>
                  <th>{{i18n "cyberforums_feicode.admin.col_event"}}</th>
                  <th>{{i18n "cyberforums_feicode.admin.col_repo"}}</th>
                  <th>{{i18n "cyberforums_feicode.admin.col_action"}}</th>
                  <th>{{i18n "cyberforums_feicode.admin.col_status"}}</th>
                  <th>{{i18n "cyberforums_feicode.admin.col_latency"}}</th>
                  <th>{{i18n "cyberforums_feicode.admin.col_summary"}}</th>
                </tr>
              </thead>
              <tbody>
                {{#each this.recentLogs as |log|}}
                  <tr>
                    <td class="cf-feicode-admin__mono">{{log.ts}}</td>
                    <td class="cf-feicode-admin__mono">{{log.event}}</td>
                    <td class="cf-feicode-admin__mono">{{log.repo}}</td>
                    <td>{{log.action}}</td>
                    <td>
                      <span class="cf-feicode-admin__tag">
                        {{log.http_status}}
                        {{log.status}}
                      </span>
                    </td>
                    <td class="cf-feicode-admin__mono">
                      {{log.duration_ms}}ms
                    </td>
                    <td>{{log.summary}}</td>
                  </tr>
                {{/each}}
              </tbody>
            </table>
          </div>
        {{else}}
          <p class="cf-feicode-admin__empty">
            {{i18n "cyberforums_feicode.admin.no_logs"}}
          </p>
        {{/if}}
      </section>
    </div>
  </template>
}
