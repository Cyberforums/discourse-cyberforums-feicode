# frozen_string_literal: true

CyberforumsFeicode::Engine.routes.draw do
  post "/webhook" => "webhooks#receive", :defaults => { format: :json }
end

Discourse::Application.routes.draw do
  mount ::CyberforumsFeicode::Engine, at: "/cyberforums-feicode"
end
