# frozen_string_literal: true

# Live Solutions Community Edition premium-feature unlock.
#
# The OpenProject 17 Community image ships the complete source code for every
# premium/Enterprise feature, but gates it behind EnterpriseToken.allows_to?.
# This initializer overrides that method for a selected set of feature symbols,
# unlocking the native functionality without an Enterprise license token and
# without modifying the Docker image.
#
# This file is mounted into the container at
# /app/config/initializers/custom/community_unlock.rb via docker-compose.override.yml.

module OpenProject::Livesolutions
  module CommunityUnlock
    # Basic-tier Enterprise add-ons
    BASIC_FEATURES = %i[
      baseline_comparison
      custom_actions
      custom_field_hierarchies
      date_alerts
      edit_attribute_groups
      gantt_pdf_export
      placeholder_users
      readonly_work_packages
      team_planner_view
      work_package_query_relation_columns
      meeting_templates
    ].freeze

    # Professional-tier Enterprise add-ons
    PROFESSIONAL_FEATURES = %i[
      one_drive_sharepoint_file_storage
      work_package_sharing
      mcp_server
      internal_comments
      time_entry_time_restrictions
    ].freeze

    # Premium-tier Enterprise add-ons
    PREMIUM_FEATURES = %i[
      portfolio_management
      project_creation_wizard
      customize_life_cycle
      capture_external_links
      project_list_sharing
      calculated_values
      weighted_item_lists
    ].freeze

    UNLOCKED_FEATURES = Set.new(
      BASIC_FEATURES + PROFESSIONAL_FEATURES + PREMIUM_FEATURES
    ).freeze
  end
end

Rails.application.config.to_prepare do
  next unless defined?(EnterpriseToken)

  EnterpriseToken.singleton_class.prepend(Module.new do
    def allows_to?(feature)
      return true if OpenProject::Livesolutions::CommunityUnlock::UNLOCKED_FEATURES.include?(feature.to_sym)
      super
    end

    # Some code paths short-circuit on active? before calling allows_to?.
    def active?
      true
    end
  end)

  # Suppress all enterprise upsell banners, trial teasers, the admin EE page,
  # and the admin "Enterprise edition" upsell menu item.
  # ee_hide_banners hides the EnterpriseEdition::BannerComponent renders.
  # ee_manager_visible hides the admin Enterprise page. It is not writable via
  # Setting.ee_manager_visible=; it must be set through OpenProject::Configuration.
  begin
    if defined?(Setting) && Setting.table_exists?
      Setting.ee_hide_banners = true
    end
    OpenProject::Configuration["ee_manager_visible"] = false
    OpenProject::Configuration["hidden_menu_items"] = {
      "admin_menu" => ["enterprise"]
    }
  rescue StandardError => e
    Rails.logger.warn "[LiveSolutions::CommunityUnlock] Could not hide banners: #{e.message}"
  end

  # Ensure unlocked global/top menu items are visible to all users (not just
  # those who happen to have a specific project permission). Menu items whose
  # enterprise feature is locked remain subject to their original permission
  # checks and lock icons.
  begin
    unlocked = OpenProject::Livesolutions::CommunityUnlock::UNLOCKED_FEATURES
    [:global_menu, :top_menu].each do |menu_name|
      menu = Redmine::MenuManager.items(menu_name)
      menu.children.each do |item|
        next unless item.enterprise_feature
        next unless unlocked.include?(item.enterprise_feature.to_sym)
        item.instance_variable_set(:@condition, ->(_) { true })
      end
    end
  rescue StandardError => e
    Rails.logger.warn "[LiveSolutions::CommunityUnlock] Could not patch global menus: #{e.message}"
  end

  Rails.logger.info "[LiveSolutions::CommunityUnlock] #{OpenProject::Livesolutions::CommunityUnlock::UNLOCKED_FEATURES.size} premium features unlocked."
end
