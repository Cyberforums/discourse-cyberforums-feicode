# frozen_string_literal: true

module ::CyberforumsFeicode
  # Serves cached latest formal release metadata for public categories mapped in
  # `cyberforums_feicode_repo_map_json`. Strictly denies private or read-restricted
  # categories and degrades gracefully to `{ release: nil }` on any failure.
  class CategoryReleasesController < ::ApplicationController
    requires_plugin PLUGIN_NAME

    skip_before_action :check_xhr, :preload_json, raise: false

    CACHE_PREFIX = "cf_feicode:cat_rel:v1:"

    def show
      unless Config.category_bar_active?
        return render json: { release: nil }
      end

      category_id = params[:category_id].to_i
      if category_id <= 0 || Config.private_category_id?(category_id)
        return render json: { release: nil }
      end

      category = ::Category.find_by(id: category_id)
      if category.nil? || category_restricted?(category)
        return render json: { release: nil }
      end

      unless guardian && guardian.can_see?(category)
        return render json: { release: nil }
      end

      full_name = Config.default_repo_for_category(category.id)
      canonical_repo = full_name ? Config.canonical_whitelisted_repo(full_name) : nil
      if canonical_repo.nil?
        return render json: { release: nil }
      end

      release = fetch_cached_release(canonical_repo)
      if release.nil?
        return render json: { release: nil }
      end

      changelog_url = find_latest_changelog_topic_url(category.id)
      payload = release.merge(
        repo: canonical_repo,
        repo_url: "#{Config.base_url}/#{canonical_repo}",
        changelog_topic_url: changelog_url,
      )

      render json: { release: payload }
    rescue StandardError
      render json: { release: nil }
    end

    private

    def category_restricted?(category)
      if category.respond_to?(:read_restricted?)
        return true if category.read_restricted?
      elsif category.respond_to?(:read_restricted)
        return true if category.read_restricted
      end

      false
    end

    def fetch_cached_release(full_name)
      owner, repo = full_name.split("/", 2)
      return nil if owner.nil? || repo.nil?

      cache_key = "#{CACHE_PREFIX}#{full_name}"
      cache_minutes = Config.category_bar_cache_minutes
      ttl = cache_minutes.respond_to?(:minutes) ? cache_minutes.minutes : (cache_minutes * 60)

      cached =
        if defined?(::Discourse) && ::Discourse.respond_to?(:cache) && ::Discourse.cache
          ::Discourse.cache.fetch(cache_key, expires_in: ttl) do
            data = ApiClient.fetch_latest_release(owner, repo)
            data ? { found: true, data: data } : { found: false }
          end
        else
          data = ApiClient.fetch_latest_release(owner, repo)
          data ? { found: true, data: data } : { found: false }
        end

      return nil unless cached.is_a?(Hash)

      found = cached.key?(:found) ? cached[:found] : cached["found"]
      data = cached.key?(:data) ? cached[:data] : cached["data"]
      return nil unless found && data.is_a?(Hash)

      data.transform_keys(&:to_sym)
    rescue StandardError
      nil
    end

    def find_latest_changelog_topic_url(category_id)
      return nil unless defined?(::Topic) && ::Topic.respond_to?(:joins)

      topic =
        ::Topic
          .joins(:tags)
          .where(
            category_id: category_id,
            visible: true,
            deleted_at: nil,
            archetype: "regular",
            tags: { name: Config::RELEASE_TAG },
          )
          .order(created_at: :desc)
          .first
      return nil unless topic

      if topic.respond_to?(:relative_url) && !topic.relative_url.to_s.empty?
        topic.relative_url.to_s
      elsif topic.respond_to?(:slug) && !topic.slug.to_s.empty?
        "/t/#{topic.slug}/#{topic.id}"
      else
        "/t/-/#{topic.id}"
      end
    rescue StandardError
      nil
    end
  end
end
