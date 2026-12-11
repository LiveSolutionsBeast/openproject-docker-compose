# frozen_string_literal: true

# budget_api_writes.rb
# Adds POST /api/v3/budgets, PATCH /api/v3/budgets/:id, and DELETE /api/v3/budgets/:id
# to OpenProject's REST API so the MCP bridge can create/update/delete budgets.
#
# Mounted at /app/config/initializers/custom/budget_api_writes.rb via
# docker-compose.override.yml.
#
# We wrap the patch in Rails.application.config.after_initialize so that
# API::V3::Budgets::BudgetsAPI and its dependencies are already loaded when
# we reopen the Grape class.

Rails.application.config.after_initialize do
  API::V3::Budgets::BudgetsAPI.class_eval do
    helpers do
      def description_from_params
        raw = params[:description]
        return nil if raw.nil?

        { format: "plain", raw: raw.to_s, html: raw.to_s }
      end

      def budget_item_attrs(items, key)
        return {} if items.nil? || !items.is_a?(Array)

        result = {}
        items.each_with_index do |item, idx|
          next unless item.is_a?(Hash)

            result[idx.to_s] = item.symbolize_keys.slice(
              :units, :cost_type_id, :comments, :amount,
              :hours, :user_id
            )
        end
        { key => result }
      end

      def budget_params_for_create
        p = {
          subject: params[:subject],
          description: description_from_params,
          fixed_date: params[:fixed_date] || Date.today,
          base_amount: params[:base_amount]
        }.compact

        p.merge!(budget_item_attrs(params[:material_items], :new_material_budget_item_attributes))
        p.merge!(budget_item_attrs(params[:labor_items], :new_labor_budget_item_attributes))

        # Ensure project is present for the contract
        p[:project] = @project
        p
      end

      def budget_params_for_update
        p = {
          subject: params[:subject],
          description: description_from_params,
          fixed_date: params[:fixed_date],
          base_amount: params[:base_amount]
        }.compact

        p.merge!(budget_item_attrs(params[:material_items], :new_material_budget_item_attributes))
        p.merge!(budget_item_attrs(params[:labor_items], :new_labor_budget_item_attributes))
        p
      end

      def render_budget_errors(contract_errors)
        errors = contract_errors.map do |e|
          {
            _type: "Error",
            errorIdentifier: "urn:openproject-org:api:v3:errors:PropertyConstraintViolation",
            message: e.message,
            details: {
              attribute: e.attribute
            }
          }
        end

        error!({ _type: "ErrorCollection", errors: errors }, 422)
      end
    end

    resources :budgets do
      post do
        @project = Project.find(params[:project_id])
        authorize_in_project(:edit_budgets, project: @project)

        call = Budgets::CreateService
          .new(user: current_user)
          .call(budget_params_for_create)

        if call.success?
          status 201
            ::API::V3::Budgets::BudgetRepresenter.new(call.result, current_user:)
        else
          render_budget_errors(call.errors)
        end
      end

      route_param :id, type: Integer, desc: "Budget ID" do
        patch do
          @budget = Budget.find(params[:id])
          authorize_in_project(:edit_budgets, project: @budget.project)

          call = Budgets::UpdateService
            .new(user: current_user, model: @budget)
            .call(budget_params_for_update)

          if call.success?
          ::API::V3::Budgets::BudgetRepresenter.new(call.result, current_user:)
          else
            render_budget_errors(call.errors)
          end
        end

        delete do
          @budget = Budget.find(params[:id])
          authorize_in_project(:edit_budgets, project: @budget.project)

          if params[:reassign_to_budget_id].present?
            target = Budget.find(params[:reassign_to_budget_id])
            if target.project_id == @budget.project_id
              @budget.work_packages.update_all(budget_id: target.id)
            else
              error!({ _type: "Error", errorIdentifier: "urn:openproject-org:api:v3:errors:PropertyConstraintViolation", message: "Reassignment budget must belong to the same project." }, 422)
            end
          else
            @budget.work_packages.update_all(budget_id: nil)
          end

          @budget.destroy!
          status 204
        end
      end
    end
  end
end
