# frozen_string_literal: true

module ::CyberforumsFeicode
  # Handles bidirectional status label sync from Forgejo/FeiCode `issues` webhooks
  # (`labeled`, `unlabeled`, and explicit `reopened` actions).
  # Maps configured FeiCode issue labels onto Discourse TG#8 status tags (`status-*`),
  # triggers `Boards::TopicSync.sync_topic`, and strictly protects private categories
  # and already `status-resolved` topics (unless explicitly reopened).
  module LabelSyncHandler
    module_function

    def handle(payload)
      return { status: "ignored", reason: "invalid_payload" } unless payload.is_a?(Hash)

      action = payload["action"].to_s.strip.downcase
      return { status: "ignored", reason: "unsupported_action" } unless %w[labeled unlabeled reopened].include?(action)

      issue = payload["issue"]
      return { status: "ignored", reason: "missing_issue" } unless issue.is_a?(Hash)

      if action != "reopened" && issue["state"].to_s.downcase == "closed"
        return { status: "ignored", reason: "issue_closed" }
      end

      label_map = Config.label_status_map
      return { status: "ignored", reason: "empty_label_map" } if label_map.empty?

      topic_ids = ResolutionHandler.extract_topic_ids_from_payload("issues", payload)
      return { status: "ignored", reason: "no_topic_references" } if topic_ids.empty?

      case action
      when "labeled"
        handle_labeled(payload, issue, topic_ids, label_map)
      when "unlabeled"
        handle_unlabeled(payload, issue, topic_ids, label_map)
      when "reopened"
        handle_reopened(issue, topic_ids, label_map)
      end
    end

    def handle_labeled(payload, issue, topic_ids, label_map)
      label_name = extract_event_label_name(payload, issue, label_map)
      target_tag = label_name ? label_map[label_name] : nil
      return { status: "ignored", reason: "unmapped_label" } unless target_tag

      apply_to_topics(topic_ids) do |topic|
        apply_status_tag(topic, target_tag: target_tag, label_map: label_map, allow_reopen: false)
      end.merge(action: "labeled", target_tag: target_tag)
    end

    def handle_unlabeled(payload, issue, topic_ids, label_map)
      removed_name = payload.dig("label", "name").to_s.strip.downcase
      removed_tag = label_map[removed_name]
      return { status: "ignored", reason: "unmapped_label" } unless removed_tag

      fallback_tag = find_active_mapped_tag(issue, label_map, exclude: removed_name)

      apply_to_topics(topic_ids) do |topic|
        if fallback_tag
          apply_status_tag(topic, target_tag: fallback_tag, label_map: label_map, allow_reopen: false)
        else
          remove_status_tag(topic, removed_tag: removed_tag)
        end
      end.merge(action: "unlabeled", removed_tag: removed_tag, fallback_tag: fallback_tag)
    end

    def handle_reopened(issue, topic_ids, label_map)
      target_tag = find_active_mapped_tag(issue, label_map) || label_map["triage"] || "status-triage"

      apply_to_topics(topic_ids) do |topic|
        apply_status_tag(topic, target_tag: target_tag, label_map: label_map, allow_reopen: true)
      end.merge(action: "reopened", target_tag: target_tag)
    end

    def apply_to_topics(topic_ids)
      updated = []
      skipped = []

      topic_ids.each do |tid|
        topic = ::Topic.find_by(id: tid)
        if topic.nil?
          skipped << { topic_id: tid, status: "skipped", reason: "not_found" }
          next
        end

        unless Config.public_topic?(topic)
          skipped << { topic_id: tid, status: "skipped", reason: "private_or_restricted" }
          next
        end

        outcome = yield(topic)
        if outcome[:status] == "updated"
          updated << outcome
        else
          skipped << outcome
        end
      end

      {
        status: updated.empty? ? "skipped" : "processed",
        updated: updated,
        skipped: skipped,
      }
    end

    def apply_status_tag(topic, target_tag:, label_map:, allow_reopen:)
      current_tags = extract_topic_tags(topic)
      has_resolved = current_tags.any? { |t| t.downcase == Config::RESOLVED_STATUS_TAG }

      if has_resolved && !allow_reopen
        return { topic_id: topic.id, status: "skipped", reason: "already_resolved" }
      end

      managed_tags = Config.managed_status_tags(label_map)
      removable = allow_reopen ? (managed_tags + [Config::RESOLVED_STATUS_TAG]).uniq : managed_tags

      next_tags = current_tags.reject { |t| removable.include?(t.downcase) }
      next_tags << target_tag unless next_tags.any? { |t| t.downcase == target_tag }

      if normalized_tag_set(current_tags) == normalized_tag_set(next_tags)
        return { topic_id: topic.id, status: "skipped", reason: "already_synced" }
      end

      guardian = ::Guardian.new(::Discourse.system_user)
      ::DiscourseTagging.tag_topic_by_names(topic, guardian, next_tags)
      ResolutionHandler.sync_boards(topic)

      { topic_id: topic.id, status: "updated", tag: target_tag }
    end

    def remove_status_tag(topic, removed_tag:)
      current_tags = extract_topic_tags(topic)
      if current_tags.any? { |t| t.downcase == Config::RESOLVED_STATUS_TAG }
        return { topic_id: topic.id, status: "skipped", reason: "already_resolved" }
      end

      unless current_tags.any? { |t| t.downcase == removed_tag }
        return { topic_id: topic.id, status: "skipped", reason: "tag_not_present" }
      end

      next_tags = current_tags.reject { |t| t.downcase == removed_tag }
      guardian = ::Guardian.new(::Discourse.system_user)
      ::DiscourseTagging.tag_topic_by_names(topic, guardian, next_tags)
      ResolutionHandler.sync_boards(topic)

      { topic_id: topic.id, status: "updated", removed_tag: removed_tag }
    end

    def extract_event_label_name(payload, issue, label_map)
      direct = payload.dig("label", "name").to_s.strip.downcase
      return direct unless direct.empty?

      Array(issue["labels"]).each do |lbl|
        next unless lbl.is_a?(Hash)

        name = lbl["name"].to_s.strip.downcase
        return name if label_map.key?(name)
      end

      nil
    end

    def find_active_mapped_tag(issue, label_map, exclude: nil)
      Array(issue["labels"]).each do |lbl|
        next unless lbl.is_a?(Hash)

        name = lbl["name"].to_s.strip.downcase
        next if name.empty? || name == exclude
        return label_map[name] if label_map.key?(name)
      end

      nil
    end

    def extract_topic_tags(topic)
      return [] unless topic.respond_to?(:tags) && topic.tags

      topic.tags.map { |t| t.respond_to?(:name) ? t.name.to_s : t.to_s }
    end

    def normalized_tag_set(tags)
      tags.map { |t| t.to_s.downcase }.uniq.sort
    end
  end
end
