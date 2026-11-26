# frozen_string_literal: true

CyberforumsFeicode::Engine.routes.draw do
  post "/webhook" => "webhooks#receive", :defaults => { format: :json }
  get "/category-release/:category_id" => "category_releases#show", :defaults => { format: :json }
  get "/admin/status" => "admin#status", :defaults => { format: :json }
  post "/admin/test-repo" => "admin#test_repo", :defaults => { format: :json }
end

Discourse::Application.routes.draw do
  mount ::CyberforumsFeicode::Engine, at: "/cyberforums-feicode"
  get "/admin/plugins/discourse-cyberforums-feicode/status" => "admin/plugins#index",
      :constraints => AdminConstraint.new
  get "/admin/plugins/cyberforums-feicode" =>
        redirect("/admin/plugins/discourse-cyberforums-feicode/status"),
      :constraints => AdminConstraint.new
end
