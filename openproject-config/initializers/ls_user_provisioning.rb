# frozen_string_literal: true

# Live Solutions — automatic global-role provisioning for staff accounts.
#
# Staff accounts reach OpenProject through Cloudflare Access SSO, which creates
# a bare user (see cloudflare_access_auth.rb). In OpenProject 17's role model
# the permission to create projects (:add_project) is a *global* permission
# (config/initializers/permissions.rb), so it can only be granted through a
# global role. The only global role every account inherits is the built-in
# "Standard global role", which ships empty — so every new account otherwise
# lands with no capability at all.
#
# This initializer grants a givable global role ("LiveSolutions User") to every
# account created with an @livesolutionsnow.com email address, at creation
# time. The role carries:
#
#   add_project        - create own projects (creator becomes project admin)
#   view_all_principals- browse the user directory / pick colleagues
#   view_user_email    - see addresses when adding members by email
#
# Idempotent: the role is created on demand and the assignment is skipped when
# the account already holds it. Mounted read-only at
# /app/config/initializers/custom/ls_user_provisioning.rb.

module OpenProject::Livesolutions
  module UserProvisioning
    ROLE_NAME = 'LiveSolutions User'
    EMAIL_DOMAIN = 'livesolutionsnow.com'
    PERMISSIONS = %w[add_project view_all_principals view_user_email].freeze

    module_function

    def role
      existing = GlobalRole.find_by(name: ROLE_NAME)
      return existing if existing

      created = GlobalRole.create!(name: ROLE_NAME)
      created.permissions = PERMISSIONS
      created.save!
      Rails.logger.info "[LiveSolutions::UserProvisioning] created global role '#{ROLE_NAME}' " \
                        "(#{PERMISSIONS.join(', ')})"
      created
    end

    def eligible?(user)
      return false unless user.class == User
      return false if user.admin?

      user.mail.to_s.downcase.end_with?("@#{EMAIL_DOMAIN}")
    end

    def assign(user)
      target_role = role
      member = Member.global.find_by(user_id: user.id) || Member.new(user_id: user.id, project_id: nil)
      member.roles = (member.roles + [target_role]).uniq
      member.save!

      Rails.logger.info "[LiveSolutions::UserProvisioning] granted '#{ROLE_NAME}' " \
                        "to ##{user.id} (#{user.mail})"
      true
    rescue StandardError => e
      Rails.logger.error "[LiveSolutions::UserProvisioning] failed for ##{user&.id}: #{e.message}"
      false
    end

    module Callbacks
      extend ActiveSupport::Concern

      included do
        after_create :livesolutions_provision_global_role
      end

      private

      def livesolutions_provision_global_role
        return unless OpenProject::Livesolutions::UserProvisioning.eligible?(self)

        OpenProject::Livesolutions::UserProvisioning.assign(self)
      end
    end
  end
end

Rails.application.config.to_prepare do
  next unless defined?(User) && defined?(GlobalRole) && defined?(Member)

  unless User.ancestors.include?(OpenProject::Livesolutions::UserProvisioning::Callbacks)
    User.include OpenProject::Livesolutions::UserProvisioning::Callbacks
  end
end
