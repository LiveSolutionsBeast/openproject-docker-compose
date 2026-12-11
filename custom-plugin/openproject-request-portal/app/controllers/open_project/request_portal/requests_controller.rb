# frozen_string_literal: true

module OpenProject
  module RequestPortal
    class RequestsController < ::ApplicationController
      # The portal is accessible to any logged-in user.
      # Auth is ensured by require_login (class-level, inherited from ApplicationController)
      # plus the custom authorize_on_request check for :show.
      # Mark all actions as having authorization checked.
      authorization_checked! :new, :create, :show, :index, :comment, :interact

      before_action :require_login
      before_action :find_request, only: %i[show comment interact terminal]
      before_action :authorize_on_request, only: %i[show comment interact terminal]
      before_action :require_approver, only: %i[interact terminal]

      # GET /request/new
      def new
        render 'open_project/request_portal/new'
      end

      # POST /request
      def create
        result = OpenProject::RequestPortal::CreateRequestService
          .new(user: User.current)
          .call(
            subject: params[:subject],
            description: params[:description],
            request_category: params[:request_category],
            urgency: params[:urgency],
            steps_to_reproduce: params[:steps_to_reproduce],
            expected_behavior: params[:expected_behavior]
          )

        if result.success?
          wp = result.result
          redirect_to "/request/#{wp.id}",
                      notice: "Request ##{wp.id} submitted successfully. " \
                              "An approver will review it shortly."
        else
          @errors = result.errors
          flash.now[:error] = "Could not submit request: #{format_errors(result.errors)}"
          render 'open_project/request_portal/new', status: :unprocessable_entity
        end
      end

      # GET /request/:id — status & timeline view
      def show
        @work_package = @wp
        @journals = @wp.journals.includes(:user).order(created_at: :desc).limit(20)
        @is_approver = User.current.allowed_in_project?(:change_work_package_status, @wp.project)
        render 'open_project/request_portal/show'
      end

      # GET /request — list of requests
      # Approvers/admins see ALL requests; regular users see only their own.
      def index
        project = Project.find_by(identifier: 'requests')
        base = project ? WorkPackage.where(project: project) : WorkPackage.none

        is_approver = project && User.current.allowed_in_project?(:change_work_package_status, project)
        if is_approver
          @work_packages = base.order(created_at: :desc).limit(50).page(params[:page])
        else
          @work_packages = base.where(author: User.current)
                               .order(created_at: :desc)
                               .limit(50)
                               .page(params[:page])
        end
        @is_approver = is_approver
        render 'open_project/request_portal/index'
      end

      # POST /request/:id/comment — post a comment on a request from the portal
      def comment
        comment_text = params[:comment].to_s.strip
        if comment_text.present?
          service = ::AddWorkPackageNoteService.new(user: User.current, work_package: @wp)
          service.call(comment_text, send_notifications: false, internal: false)
          redirect_to "/request/#{@wp.id}", notice: "Comment posted."
        else
          redirect_to "/request/#{@wp.id}", alert: "Comment cannot be empty."
        end
      end

      # POST /request/:id/interact — approver launches a live terminal session
      # to interact with the agent working on this request.
      def interact
        # Generate a one-time session token and redirect to the host terminal receiver.
        # The receiver (port 8799) has an /interact endpoint that streams an interactive
        # opencode session tied to this WP's branch.
        session_token = SecureRandom.hex(16)
        wp_id = @wp.id

        # Persist the session token in a directory shared with the host-side
        # Flask receiver. The web container writes here; the receiver reads
        # the same path via the host bind-mount at ~/ai-stack/request-portal-tokens.
        token_dir = '/var/lib/op-request-portal/interact'
        FileUtils.mkdir_p(token_dir) unless Dir.exist?(token_dir)
        File.write(File.join(token_dir, "#{wp_id}.token"), session_token)

        receiver_host = request.host_with_port
        scheme = request.ssl? ? 'https' : 'http'
        interact_url = "#{scheme}://#{receiver_host}/agent-terminal/interact?wp_id=#{wp_id}&token=#{session_token}"

        redirect_to interact_url, allow_other_host: true
      end

      private

      def find_request
        @wp = WorkPackage.find_by(id: params[:id])
        if @wp.nil?
          render_404
          return
        end
        # Only the Requests project is in scope
        unless @wp.project.identifier == 'requests'
          render_404
        end
      end

      def authorize_on_request
        # Author: can always view their own request.
        # Approvers/admins: can view any request.
        # Others: denied.
        unless @wp.author_id == User.current.id ||
               User.current.allowed_in_project?(:view_work_packages, @wp.project)
          render_403
        end
      end

      def require_approver
        unless User.current.allowed_in_project?(:change_work_package_status, @wp.project)
          render_403
        end
      end

      def format_errors(errors)
        if errors.respond_to?(:full_messages)
          errors.full_messages.join(', ')
        elsif errors.is_a?(Hash)
          errors.values.join(', ')
        else
          errors.to_s
        end
      end
    end
  end
end