# frozen_string_literal: true

# ActsAsOpEngine unshifts this file into the host app's route load path,
# so routes are drawn in the host app context (Rails.application.routes.draw),
# not in the engine context. Controllers are referenced by their path
# (open_project/request_portal/requests) which Rails resolves to the
# namespaced OpenProject::RequestPortal::RequestsController.
Rails.application.routes.draw do
  # Primary portal route: /request  (list + new submission form)
  #                     /request/:id (status / timeline view)
  get  'request',          to: 'open_project/request_portal/requests#index',  as: :request_portal_index
  get  'request/new',      to: 'open_project/request_portal/requests#new',   as: :request_portal_new
  post 'request',          to: 'open_project/request_portal/requests#create', as: :request_portal_create
  get  'request/:id',      to: 'open_project/request_portal/requests#show',   as: :request_portal_show
  post 'request/:id/comment', to: 'open_project/request_portal/requests#comment', as: :request_portal_comment
  get  'request/:id/terminal', to: 'open_project/request_portal/requests#interact', as: :request_portal_interact
end