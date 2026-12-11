# frozen_string_literal: true

require 'open_project/plugins'

module OpenProject
  module RequestPortal
    class Engine < ::Rails::Engine
      engine_name :openproject_request_portal

      include OpenProject::Plugins::ActsAsOpEngine

      # Bug fix #4: Zeitwerk can't camelize the hyphenated gem entry point file
      # 'lib/openproject-request-portal.rb' → invalid constant name.
      # Tell Zeitwerk to ignore this file — it's require'd manually by Bundler
      # via the gemspec's require_paths.
      initializer 'openproject_request_portal.zeitwerk_ignore' do
        Rails.autoloaders.each do |autoloader|
          autoloader.ignore(root.join('lib', 'openproject-request-portal.rb'))
        end
      end

      # Register the plugin with Redmine's plugin system.
      # The block is evaluated in Redmine::Plugin context,
      # so we can define menu items and permissions here.
      register 'openproject-request-portal',
               author: 'Live Solutions',
               author_url: 'https://livesolutionsnow.com',
               description: 'Request portal — simplified form for users to submit requests ' \
                            'that flow through admin approval to AI-powered delivery.',
               version: '1.0.0',
               requires_openproject: '>= 17.0.0' do
        # Add a left-sidebar menu item (context: :modules) linking to the portal.
        # The top_menu with context: :modules renders in the Angular SPA's
        # left-hand sidebar navigation — the primary nav for all logged-in users.
        # icon: "plus" → a "+" icon indicating "submit a request".
         menu :top_menu,
              :request_portal,
              { controller: '/open_project/request_portal/requests', action: 'new' },
              caption: 'Feature Request',
              icon: 'plus',
              context: :modules,
              if: ->(_) { User.current&.logged? }

        # Register a permission for submitting requests (any logged-in user).
        # permissible_on: :global — not project-scoped, any logged-in user can submit.
        # Deferred to reloader.to_prepare because OpenProject::AccessControl
        # is not yet loaded during the initializer-phase register block.
        plugin = self
        Rails.application.reloader.to_prepare do
          plugin.permission :submit_requests, {}, permissible_on: :global, require: :loggedin
        end
      end

      # Precompile the portal stylesheet
      assets %w[request_portal/portal.css]

      # Register the hook listener for injecting portal CSS into <head>.
      # The hooks.rb file defines a class inheriting from OpenProject::Hook::ViewListener,
      # which auto-registers via the inherited callback. We just need to require it
      # after the OpenProject::Hook system is loaded (to_prepare ensures that).
      config.to_prepare do
        require 'open_project/request_portal/hooks'
      end
    end
  end
end