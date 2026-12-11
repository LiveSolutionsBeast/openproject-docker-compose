# frozen_string_literal: true

# Draw request portal routes in the host application.
# The controller, views, and service are mounted into /app/app/* via docker-compose.
Rails.application.routes.draw do
  get  'request',          to: 'open_project/request_portal/requests#index',  as: :request_portal_index
  get  'request/new',      to: 'open_project/request_portal/requests#new',   as: :request_portal_new
  post 'request',          to: 'open_project/request_portal/requests#create', as: :request_portal_create
  get  'request/:id',      to: 'open_project/request_portal/requests#show',   as: :request_portal_show
  post 'request/:id/comment', to: 'open_project/request_portal/requests#comment', as: :request_portal_comment
  get  'request/:id/terminal', to: 'open_project/request_portal/requests#interact', as: :request_portal_interact
end
