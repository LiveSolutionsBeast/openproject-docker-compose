# frozen_string_literal: true

# Live Solutions — add a "Send from name" setting to the Community Edition.
#
# OpenProject only exposes a single "mail_from" email field in the admin mail
# settings. This initializer registers an additional Setting called
# `mail_from_name` and patches ApplicationMailer so the display name is used on
# all outgoing email.

Rails.application.config.to_prepare do
  # 1. Register the setting.
  unless Settings::Definition.exists?(:mail_from_name)
    Settings::Definition.add(
      :mail_from_name,
      default: "Live Solutions",
      format: :string,
      description: "Display name used as the sender for outgoing email."
    )
  end

  # 2. Patch the mailer default from address to include the display name.
  require_dependency "application_mailer"

  ApplicationMailer.class_eval do
    # Override the default from to use "Display Name <email>".
    default from: Proc.new {
      email = Setting.mail_from
      name = Setting.mail_from_name.presence

      if name.present? && email.present?
        # If the email address already contains a display name, keep it as-is.
        email.include?("<") ? email : %("#{name}" <#{email}>)
      else
        email
      end
    }
  end

  # 3. Add the field to the mail notifications settings form.
  #    Primer::Forms stores the form definition in @__vcf_form_block. Calling
  #    settings_form again would replace the whole block, so we preserve the
  #    original definition and chain our new field onto it.
  begin
    require_dependency "admin/settings/mail_notifications_setting_form"

    form_class = Admin::Settings::MailNotificationsSettingForm
    original_block = form_class.instance_variable_get(:@__vcf_form_block)

    form_class.class_eval do
      settings_form do |f|
        instance_exec(f, &original_block) if original_block

        if @deliveries
          f.text_field(
            name: :mail_from_name,
            input_width: :medium,
            caption: "Display name shown as the sender of outgoing email (e.g. Live Solutions)."
          )
        end
      end
    end
  rescue StandardError => e
    Rails.logger.warn "[LiveSolutions::MailFromName] Could not patch mail form: #{e.message}"
  end
end
