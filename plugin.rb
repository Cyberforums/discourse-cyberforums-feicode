# frozen_string_literal: true

# name: discourse-cyberforums-feicode
# about: Deep FeiCode/Forgejo integration for Cyberforums (rich Onebox cards, release & PR/Issue webhooks, and forum-to-FeiCode issue sync).
# meta_topic_id:
# version: 0.1.0
# authors: WenPai / Cyberforums Engineering
# url: https://feicode.com/Cyberforums/discourse-cyberforums-feicode
# required_version: 2026.11.0

enabled_site_setting :cyberforums_feicode_enabled

module ::CyberforumsFeicode
  PLUGIN_NAME = "discourse-cyberforums-feicode"
end

require_relative "lib/cyberforums_feicode/engine"

# Must remain top-level (outside after_initialize) so Discourse compiles and ships the stylesheet.
register_asset "stylesheets/feicode-onebox.scss"

after_initialize do
  require_relative "lib/cyberforums_feicode/config"
  require_relative "lib/cyberforums_feicode/url_parser"
  require_relative "lib/cyberforums_feicode/api_client"
  require_relative "lib/cyberforums_feicode/onebox_engine"
  require_relative "lib/cyberforums_feicode/webhook_verifier"
  require_relative "lib/cyberforums_feicode/release_handler"
  require_relative "lib/cyberforums_feicode/resolution_handler"
  require_relative "lib/cyberforums_feicode/issue_creator"
  require_relative "app/controllers/cyberforums_feicode/webhooks_controller"

  register_topic_custom_field_type("feicode_release_key", :string)
  register_topic_custom_field_type("feicode_resolved_refs", :string)
  register_topic_custom_field_type("feicode_issue_url", :string)

  on(:topic_tags_changed) do |topic, *args|
    CyberforumsFeicode::IssueCreator.on_topic_tags_changed(topic, *args)
  end
end
