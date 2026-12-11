# frozen_string_literal: true

# Live Solutions — Community Edition outbound email suppression.
#
# OpenProject locks the email notifications settings UI when the delivery method
# is set to :test. To keep the UI editable (from address/name, salutation,
# header/footer, SMTP settings) while preventing any real email from leaving the
# server, we keep EMAIL_DELIVERY_METHOD=smtp and suppress delivery at the last
# moment via a Mail interceptor.
#
# To actually send email, set the environment variable LS_ALLOW_OUTBOUND_EMAIL=true
# and restart the OpenProject containers.

module LiveSolutions
  module SuppressOutboundEmail
    module_function

    def delivering_email(mail)
      return if ENV["LS_ALLOW_OUTBOUND_EMAIL"] == "true"

      mail.perform_deliveries = false

      Rails.logger.info(
        "[LiveSolutions::SuppressOutboundEmail] Dropped email to " \
        "#{mail.to.inspect} (subject: #{mail.subject.inspect}) — outbound email disabled."
      )
    end
  end
end

Rails.application.config.after_initialize do
  Mail.register_interceptor(LiveSolutions::SuppressOutboundEmail)

  # Also make sure the settings UI believes delivery is configured.  This keeps
  # the "Send test email" link available (the test mail will be suppressed too).
  ActionMailer::Base.perform_deliveries = true if ENV["LS_ALLOW_OUTBOUND_EMAIL"] != "true"
end
