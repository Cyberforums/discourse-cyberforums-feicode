import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { action } from "@ember/object";
import didInsert from "@ember/render-modifiers/modifiers/did-insert";
import didUpdate from "@ember/render-modifiers/modifiers/did-update";
import { service } from "@ember/service";
import icon from "discourse/ui-kit/helpers/d-icon";
import { ajax } from "discourse/lib/ajax";
import Category from "discourse/models/category";
import { i18n } from "discourse-i18n";

const CLIENT_CACHE_TTL_MS = 120_000;
const releaseCache = new Map();

function isSafeUrl(url) {
  if (typeof url !== "string") {
    return false;
  }
  const trimmed = url.trim();
  if (!trimmed) {
    return false;
  }
  if (trimmed.startsWith("https://") || trimmed.startsWith("http://")) {
    return true;
  }
  return trimmed.startsWith("/") && !trimmed.startsWith("//");
}

function isExternalUrl(url) {
  return typeof url === "string" && /^https?:\/\//i.test(url.trim());
}

function formatSize(bytes) {
  const n = Number(bytes);
  if (!Number.isFinite(n) || n <= 0) {
    return null;
  }
  if (n >= 1024 * 1024) {
    return `${(n / (1024 * 1024)).toFixed(1)} MB`;
  }
  if (n >= 1024) {
    return `${Math.round(n / 1024)} KB`;
  }
  return `${n} B`;
}

export default class FeicodeReleaseBar extends Component {
  @service router;
  @service siteSettings;

  @tracked release = null;
  @tracked activeCategoryId = null;

  #requestSeq = 0;

  static shouldRender(_args, helper) {
    return Boolean(
      helper.siteSettings?.cyberforums_feicode_enabled &&
        helper.siteSettings?.cyberforums_feicode_category_bar_enabled
    );
  }

  get currentCategory() {
    if (this.args?.outletArgs?.category) {
      return this.args.outletArgs.category;
    }
    const slugPath =
      this.router?.currentRoute?.params?.category_slug_path_with_id;
    if (slugPath) {
      return Category.findBySlugPathWithID(slugPath);
    }
    return null;
  }

  get currentCategoryId() {
    if (
      !this.siteSettings?.cyberforums_feicode_enabled ||
      !this.siteSettings?.cyberforums_feicode_category_bar_enabled
    ) {
      return null;
    }

    const category = this.currentCategory;
    if (!category || category.read_restricted || !category.id) {
      return null;
    }

    return category.id;
  }

  get shouldShow() {
    return Boolean(
      this.release &&
        this.currentCategoryId &&
        this.activeCategoryId === this.currentCategoryId &&
        this.release.tag_name
    );
  }

  get publishedDate() {
    const raw = this.release?.published_at;
    if (typeof raw !== "string" || raw.length < 10) {
      return null;
    }
    return raw.slice(0, 10);
  }

  get assetSizeLabel() {
    return formatSize(this.release?.asset_size);
  }

  get downloadUrl() {
    const url = this.release?.download_url;
    return isSafeUrl(url) ? url : null;
  }

  get changelogUrl() {
    const topicUrl = this.release?.changelog_topic_url;
    if (isSafeUrl(topicUrl)) {
      return topicUrl;
    }
    const releaseUrl = this.release?.html_url;
    return isSafeUrl(releaseUrl) ? releaseUrl : null;
  }

  get changelogIsExternal() {
    return isExternalUrl(this.changelogUrl);
  }

  get repoUrl() {
    const url = this.release?.repo_url;
    return isSafeUrl(url) ? url : null;
  }

  get barAriaLabel() {
    return i18n("cyberforums_feicode.release_bar.aria_label");
  }

  @action
  async syncRelease() {
    const cid = this.currentCategoryId;
    const seq = ++this.#requestSeq;

    if (!cid) {
      this.release = null;
      this.activeCategoryId = null;
      return;
    }

    const cached = releaseCache.get(cid);
    if (cached && Date.now() - cached.fetchedAt < CLIENT_CACHE_TTL_MS) {
      this.release = cached.release;
      this.activeCategoryId = cid;
      return;
    }

    try {
      const data = await ajax(
        `/cyberforums-feicode/category-release/${cid}.json`
      );
      if (seq !== this.#requestSeq || this.isDestroying || this.isDestroyed) {
        return;
      }
      const nextRelease = data?.release || null;
      releaseCache.set(cid, { release: nextRelease, fetchedAt: Date.now() });
      this.release = nextRelease;
      this.activeCategoryId = cid;
    } catch {
      if (seq === this.#requestSeq && !this.isDestroying && !this.isDestroyed) {
        this.release = null;
        this.activeCategoryId = cid;
      }
    }
  }

  <template>
    <div
      class="cf-feicode-release-bar-anchor"
      {{didInsert this.syncRelease}}
      {{didUpdate this.syncRelease this.currentCategoryId}}
    >
      {{#if this.shouldShow}}
        <aside
          class="cf-feicode-release-bar"
          aria-label={{this.barAriaLabel}}
        >
          <div class="cf-feicode-release-bar__meta">
            <span class="cf-feicode-release-bar__label">
              {{icon "tag" class="cf-feicode-release-bar__icon"}}
              {{i18n "cyberforums_feicode.release_bar.latest_release"}}
            </span>

            {{#if this.repoUrl}}
              <a
                class="cf-feicode-release-bar__repo"
                href={{this.repoUrl}}
                target="_blank"
                rel="noopener noreferrer"
              >
                {{this.release.repo}}
              </a>
            {{else}}
              <span class="cf-feicode-release-bar__repo">
                {{this.release.repo}}
              </span>
            {{/if}}

            <span class="cf-feicode-release-bar__tag">
              {{this.release.tag_name}}
            </span>

            {{#if this.publishedDate}}
              <span class="cf-feicode-release-bar__date">
                {{this.publishedDate}}
              </span>
            {{/if}}

            {{#if this.assetSizeLabel}}
              <span class="cf-feicode-release-bar__size">
                {{this.assetSizeLabel}}
              </span>
            {{/if}}
          </div>

          <div class="cf-feicode-release-bar__actions">
            {{#if this.downloadUrl}}
              <a
                class="cf-feicode-release-bar__btn cf-feicode-release-bar__btn--primary"
                href={{this.downloadUrl}}
                target="_blank"
                rel="noopener noreferrer"
              >
                {{icon "download" class="cf-feicode-release-bar__btn-icon"}}
                <span>{{i18n "cyberforums_feicode.release_bar.download"}}</span>
              </a>
            {{/if}}

            {{#if this.changelogUrl}}
              {{#if this.changelogIsExternal}}
                <a
                  class="cf-feicode-release-bar__btn"
                  href={{this.changelogUrl}}
                  target="_blank"
                  rel="noopener noreferrer"
                >
                  {{icon "list" class="cf-feicode-release-bar__btn-icon"}}
                  <span>{{i18n
                      "cyberforums_feicode.release_bar.changelog"
                    }}</span>
                </a>
              {{else}}
                <a
                  class="cf-feicode-release-bar__btn"
                  href={{this.changelogUrl}}
                >
                  {{icon "list" class="cf-feicode-release-bar__btn-icon"}}
                  <span>{{i18n
                      "cyberforums_feicode.release_bar.changelog"
                    }}</span>
                </a>
              {{/if}}
            {{/if}}

            {{#if this.repoUrl}}
              <a
                class="cf-feicode-release-bar__btn"
                href={{this.repoUrl}}
                target="_blank"
                rel="noopener noreferrer"
              >
                {{icon "code" class="cf-feicode-release-bar__btn-icon"}}
                <span>{{i18n "cyberforums_feicode.release_bar.source"}}</span>
              </a>
            {{/if}}
          </div>
        </aside>
      {{/if}}
    </div>
  </template>
}
