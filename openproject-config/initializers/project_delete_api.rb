# frozen_string_literal: true

# project_delete_api.rb
# Adds DELETE /api/v3/projects/:id to OpenProject's REST API.
#
# OpenProject ships with GET/POST/PATCH for projects but no DELETE.
# This initializer mounts a generic Delete endpoint backed by
# Projects::DeleteService, the same service used by the admin UI.
#
# Mounted at /app/config/initializers/custom/project_delete_api.rb via
# docker-compose.override.yml.

Rails.application.config.after_initialize do
  API::V3::Projects::ProjectsAPI.class_eval do
    resources :projects do
      route_param :id do
        delete &::API::V3::Utilities::Endpoints::Delete
                  .new(model: Project, process_service: Projects::DeleteService)
                  .mount
      end
    end
  end
end
