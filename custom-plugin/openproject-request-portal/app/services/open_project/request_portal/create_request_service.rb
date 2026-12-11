# frozen_string_literal: true

module OpenProject
  module RequestPortal
    # Service that creates a WorkPackage in the "Requests" project from portal form input.
    # Wraps WorkPackages::CreateService so all validation, journaling, and notifications
    # happen through the canonical OpenProject path.
    class CreateRequestService < ::BaseServices::BaseCallable
      REQUEST_PROJECT_IDENTIFIER = 'requests'
      REQUEST_TYPE_NAME          = 'Request'
      REQUESTED_STATUS_NAME      = 'Requested'

      attr_reader :user

      def initialize(user:)
        super()
        @user = user
      end

      def perform
        project = Project.find_by(identifier: REQUEST_PROJECT_IDENTIFIER)
        return failure(:project_not_found, 'Requests project not found') unless project

        type = Type.find_by(name: REQUEST_TYPE_NAME)
        return failure(:type_not_found, 'Request type not found') unless type

        status = Status.find_by(name: REQUESTED_STATUS_NAME)
        return failure(:status_not_found, 'Requested status not found') unless status

        wp = WorkPackage.new
        wp.project = project
        wp.type    = type
        wp.status  = status
        # Author is auto-set by WorkPackages::SetAttributesService#set_default_author
        # (work_package.author ||= user) — do NOT set it here or the contract
        # will reject it as "not writable" for non-admin users.
        wp.subject = params[:subject].to_s.strip
        wp.description = params[:description].to_s

        # Custom fields: category, urgency, steps_to_reproduce, expected_behavior
        # These are WorkPackageCustomField ids 1-4 (created in Phase 1).
        # For list fields (id 1 and 2), the value must be the CustomOption id as string.
        cf_values = {}
        cf_values[1] = resolve_list_option(1, params[:request_category]) if params[:request_category].present?
        cf_values[2] = resolve_list_option(2, params[:urgency])            if params[:urgency].present?
        cf_values[3] = params[:steps_to_reproduce].to_s                     if params[:steps_to_reproduce].present?
        cf_values[4] = params[:expected_behavior].to_s                     if params[:expected_behavior].present?
        wp.custom_field_values = cf_values if cf_values.any?

        ::WorkPackages::CreateService
          .new(user: user)
          .call(work_package: wp, send_notifications: false)
      end

      private

      # Resolve a list custom field's option value to its CustomOption id string.
      # For list CFs, custom_field_values expects the CustomOption id as a string,
      # not the human-readable value.
      def resolve_list_option(custom_field_id, value_string)
        cf = CustomField.find_by(id: custom_field_id)
        return value_string.to_s unless cf

        option = cf.custom_options.find_by(value: value_string)
        option ? option.id.to_s : value_string.to_s
      end

      def failure(code, message)
        result = ::ServiceResult.new(success: false)
        result.errors = { code => message }
        result
      end
    end
  end
end