# frozen_string_literal: true

# Live Solutions Cloudflare Access header-based automatic authentication.
# This initializer patches Accounts::CurrentUser so that requests arriving with a
# trusted Cf-Access-Authenticated-User-Email header are automatically logged in
# (and the user is created if missing), similar to Open-WebUI's CF Access flow.
# It also registers a hook listener to inject the Live Solutions brand stylesheet.

module OpenProject::Livesolutions
  module CloudflareAccessAuth
    def find_current_user
      user = current_cloudflare_user
      return user if user&.logged? && user&.active?

      super
    end

    private

    def current_cloudflare_user
      return nil unless ENV.fetch('TRUST_CF_ACCESS_EMAIL', 'false').to_s == 'true'

      email = request.headers['Cf-Access-Authenticated-User-Email'].presence
      return nil if email.blank?

      email = email.downcase.strip
      return nil unless valid_email?(email)

      # If already logged in via session as the same CF user, do not reset the session.
      if session[:user_id].present?
        existing = User.active.find_by(id: session[:user_id])
        return existing if existing && existing.mail&.downcase == email
      end

      user = User.active.find_by(mail: email) || create_cloudflare_user(email)
      return nil unless user&.active?

      login_user(user)
      user
    rescue StandardError => e
      Rails.logger.error "[CloudflareAccessAuth] failed for #{email}: #{e.message}"
      Rails.logger.error e.backtrace.first(5).join("\n")
      nil
    end

    def create_cloudflare_user(email)
      # Cloudflare Access may only send the email header. Derive a sensible display name.
      email_local = email.split('@').first.to_s
      name_header = request.headers['Cf-Access-Authenticated-User-Name'].presence

      firstname, lastname = if name_header.present?
                              split_name(name_header)
                            else
                              [titleize_name_part(email_local), '']
                            end

      # OpenProject requires firstname + lastname to be present.
      lastname = 'Live Solutions' if lastname.blank?

      login = unique_login_from_email(email)
      password = SecureRandom.hex(32)

      user = User.new(
        mail: email,
        login: login,
        firstname: firstname,
        lastname: lastname,
        status: User.statuses[:active],
        admin: false,
        password: password,
        password_confirmation: password
      )

      user.save(validate: false)
      user
    end

    def split_name(name)
      parts = name.to_s.strip.split
      if parts.length > 1
        [titleize_name_part(parts.first), parts[1..-1].join(' ')]
      else
        [titleize_name_part(parts.first), '']
      end
    end

    def titleize_name_part(part)
      part.to_s.strip.split(/[._\-]/).map { |w| w.capitalize }.join(' ')
    end

    def unique_login_from_email(email)
      local = email.split('@').first.to_s.downcase
      local = local.gsub(/[^a-z0-9_\-.]/, '_')[0, 60]
      return email.gsub(/[^a-z0-9_\-.@]/, '_')[0, 60] if local.blank?

      base = local
      counter = 0
      while User.exists?(login: base)
        counter += 1
        suffix = "_#{counter}"
        base = "#{local[0, 60 - suffix.length]}#{suffix}"
      end
      base
    end

    def valid_email?(email)
      email.match?(URI::MailTo::EMAIL_REGEXP)
    end
  end
end

Rails.application.config.to_prepare do
  Accounts::CurrentUser.prepend OpenProject::Livesolutions::CloudflareAccessAuth

  # Register a Redmine/OP hook listener to inject the Live Solutions brand stylesheet.
  # This mirrors what the openproject-livesolutions plugin's Hooks::HtmlHeadHook would do,
  # but because custom plugins are not auto-loaded in Community edition we register it
  # directly from this initializer once Redmine::Hook is available.
  begin
    require 'open_project/hook' unless defined?(OpenProject::Hook)
    unless defined?(OpenProject::Livesolutions::HtmlHeadHook)
      OpenProject::Livesolutions.const_set(:HtmlHeadHook, Class.new(OpenProject::Hook::ViewListener) do
          def view_layouts_base_html_head(_context)
            version = Time.now.strftime('%Y%m%d%H%M')
            "<link rel=\"stylesheet\" href=\"/stylesheets/livesolutions-theme.css?v=#{version}\" media=\"all\">".html_safe
          end

      end)
    end
  rescue StandardError => e
    Rails.logger.warn "[LiveSolutions] Could not register HtmlHeadHook: #{e.message}"
  end
end
