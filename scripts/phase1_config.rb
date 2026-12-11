# frozen_string_literal: true
# Phase 1: OpenProject Request Portal Configuration
# Creates: Requests project, Request type, 7 statuses, 3 roles, 4 custom fields,
#          AI service account + token, workflow transitions, 3 Custom Actions
# Idempotent: checks for existing records before creating

results = { created: [], skipped: [], errors: [] }

def log_result(results, type, msg)
  results[type] << msg
  puts "[#{type.upcase}] #{msg}"
end

# ============================================================
# 1. Create Statuses
# ============================================================
statuses_config = [
  { name: "Requested",         is_closed: false, is_readonly: false, is_default: false },
  { name: "Pending Approval",  is_closed: false, is_readonly: true,  is_default: false },
  { name: "Approved",          is_closed: false, is_readonly: true,  is_default: false },
  { name: "In Progress (AI)",  is_closed: false, is_readonly: true,  is_default: false },
  { name: "In QA",             is_closed: false, is_readonly: true,  is_default: false },
  { name: "Ready to Launch",   is_closed: false, is_readonly: true,  is_default: false },
  { name: "Deployed",          is_closed: true,  is_readonly: false, is_default: false }
]

status_ids = {}
statuses_config.each do |cfg|
  s = Status.find_by(name: cfg[:name])
  if s
    status_ids[cfg[:name]] = s.id
    log_result(results, :skipped, "Status '#{cfg[:name]}' (id=#{s.id})")
  else
    s = Status.create!(cfg.merge(position: Status.maximum(:position).to_i + 1))
    status_ids[cfg[:name]] = s.id
    log_result(results, :created, "Status '#{cfg[:name]}' (id=#{s.id})")
  end
end

# Also grab existing Rejected status
rejected = Status.find_by(name: "Rejected")
status_ids["Rejected"] = rejected.id if rejected
log_result(results, :skipped, "Status 'Rejected' (id=#{rejected.id})") if rejected

# ============================================================
# 2. Create the "Requests" Project
# ============================================================
project = Project.find_by(identifier: "requests")
if project
  log_result(results, :skipped, "Project 'requests' (id=#{project.id})")
else
  project = Project.create!(
    name: "Requests",
    identifier: "requests",
    description: "User request portal for bug reports, feature requests, and troubleshooting. " \
                 "Requests are approved by admins and delivered by the AI agent.",
    public: false,
    active: true,
    workspace_type: "project"
  )
  log_result(results, :created, "Project 'requests' (id=#{project.id})")
end

# Enable the work_package_tracking module on the project (required for WP permissions to work)
unless project.enabled_module_names.include?("work_package_tracking")
  project.enabled_module_names = ["work_package_tracking"]
  project.save!
  log_result(results, :created, "Enabled module 'work_package_tracking' on Requests project")
else
  log_result(results, :skipped, "Module 'work_package_tracking' already enabled")
end

# ============================================================
# 3. Create the "Request" Type
# ============================================================
request_type = Type.find_by(name: "Request")
if request_type
  log_result(results, :skipped, "Type 'Request' (id=#{request_type.id})")
else
  request_type = Type.create!(
    name: "Request",
    is_standard: false,
    is_milestone: false,
    is_default: false,
    position: Type.maximum(:position).to_i + 1,
    description: "A user-submitted request for the AI agent to implement"
  )
  log_result(results, :created, "Type 'Request' (id=#{request_type.id})")
end

# Associate Type with the Project (habtm)
unless request_type.projects.include?(project)
  request_type.projects << project
  log_result(results, :created, "Type<->Project association")
else
  log_result(results, :skipped, "Type<->Project association")
end

# ============================================================
# 4. Create Custom Fields
# ============================================================
cf_config = [
  { name: "Request Category",      field_format: "list",    is_required: true,  possible_values: ["Bug", "Feature", "Question", "Other"] },
  { name: "Urgency",               field_format: "list",    is_required: true,  possible_values: ["Low", "Normal", "High", "Urgent"] },
  { name: "Steps to Reproduce",    field_format: "text",    is_required: false },
  { name: "Expected Behavior",     field_format: "text",    is_required: false }
]

cf_ids = {}
cf_config.each do |cfg|
  cf = WorkPackageCustomField.find_by(name: cfg[:name])
  if cf
    cf_ids[cfg[:name]] = cf.id
    log_result(results, :skipped, "CustomField '#{cfg[:name]}' (id=#{cf.id})")
  else
    attrs = {
      name: cfg[:name],
      field_format: cfg[:field_format],
      is_required: cfg[:is_required],
      is_for_all: true,  # available in all projects initially; we scope via type below
      is_filter: true,
      searchable: true
    }
    cf = WorkPackageCustomField.create!(attrs)
    cf_ids[cfg[:name]] = cf.id

    # Set possible values for list fields (accepts array of strings, builds CustomOption records)
    if cfg[:possible_values]
      cf.possible_values = cfg[:possible_values]
      cf.save!
    end

    log_result(results, :created, "CustomField '#{cfg[:name]}' (id=#{cf.id})")
  end

  # Associate CF with the Request type
  unless request_type.custom_fields.include?(cf)
    request_type.custom_fields << cf
    log_result(results, :created, "CF '#{cfg[:name]}' <-> Type 'Request'")
  end
end

# ============================================================
# 5. Create Roles
# ============================================================
role_permissions = {
  "Requester" => %w[
    view_work_packages
    add_work_packages
    add_work_package_comments
    edit_own_work_package_comments
    save_queries
    view_calendar
  ],
  "Approver" => %w[
    view_work_packages
    edit_work_packages
    add_work_packages
    change_work_package_status
    add_work_package_comments
    edit_own_work_package_comments
    manage_work_package_relations
    save_queries
    view_calendar
    manage_public_queries
  ],
  "AI Agent" => %w[
    view_work_packages
    add_work_packages
    edit_work_packages
    change_work_package_status
    add_work_package_comments
    edit_own_work_package_comments
    manage_work_package_relations
    save_queries
  ]
}

role_ids = {}
role_permissions.each do |role_name, perms|
  role = Role.find_by(name: role_name, type: "ProjectRole")
  if role
    role_ids[role_name] = role.id
    log_result(results, :skipped, "Role '#{role_name}' (id=#{role.id})")
  else
    role = ProjectRole.create!(
      name: role_name,
      position: Role.maximum(:position).to_i + 1,
      builtin: 0
    )
    role_ids[role_name] = role.id

    # Set permissions via RolePermission
    perms.each do |perm|
      RolePermission.create!(role: role, permission: perm)
    end

    log_result(results, :created, "Role '#{role_name}' (id=#{role.id}) with #{perms.size} permissions")
  end
end

# ============================================================
# 6. Create AI Service Account User
# ============================================================
ai_user = User.find_by(login: "ai-agent-bot")
if ai_user
  log_result(results, :skipped, "User 'ai-agent-bot' (id=#{ai_user.id})")
else
  ai_user = User.create!(
    login: "ai-agent-bot",
    firstname: "AI",
    lastname: "Agent",
    mail: "ai-agent-bot@livesolutionsnow.com",
    admin: false,
    status: "active",  # User.status enum: active=1
    language: "en"
  )
  log_result(results, :created, "User 'ai-agent-bot' (id=#{ai_user.id})")
end

# Create API token for AI user
existing_token = Token::API.where(user_id: ai_user.id).first
if existing_token
  log_result(results, :skipped, "Token::API for ai-agent-bot (id=#{existing_token.id})")
else
  token = Token::API.create!(user: ai_user)
  # The plaintext value is only available right after create
  log_result(results, :created, "Token::API for ai-agent-bot (id=#{token.id}) VALUE=#{token.value}")
end

# ============================================================
# 7. Assign Roles to the Project via Member + MemberRole
# ============================================================
# AI Agent role -> ai-agent-bot user
[ai_user].each do |user|
  member = Member.find_by(user_id: user.id, project_id: project.id)
  if member
    log_result(results, :skipped, "Member for #{user.login} in 'requests'")
  else
    # Member requires roles at creation time (validation: "Roles need to be assigned")
    member = Member.new(user: user, project: project)
    member.roles << Role.find(role_ids["AI Agent"])
    member.save!
    log_result(results, :created, "Member+MemberRole for #{user.login} -> AI Agent role")
  end
end

# ============================================================
# 8. Configure Workflow Transitions
# ============================================================
# Workflow: type_id, old_status_id, new_status_id, role_id, assignee (bool), author (bool)
# We create transitions for each role

workflow_config = {
  "Requester" => [
    # Requester can't transition out of Requested (no transitions)
  ],
  "Approver" => [
    ["Requested", "Pending Approval"],
    ["Requested", "Approved"],
    ["Pending Approval", "Approved"],
    ["Pending Approval", "Rejected"],
    ["Requested", "Rejected"],
    ["Ready to Launch", "Deployed"],
    ["Ready to Launch", "Rejected"],
    ["In QA", "Ready to Launch"],
    ["In QA", "Rejected"],
    ["In Progress (AI)", "Rejected"]
  ],
  "AI Agent" => [
    ["Approved", "In Progress (AI)"],
    ["In Progress (AI)", "In QA"],
    ["In QA", "Ready to Launch"],
    ["In Progress (AI)", "Ready to Launch"]
    # AI Agent CANNOT transition to Deployed (human-only)
  ]
}

workflow_config.each do |role_name, transitions|
  transitions.each do |old_name, new_name|
    old_id = status_ids[old_name]
    new_id = status_ids[new_name]
    next unless old_id && new_id

    # Check if this workflow already exists
    existing = Workflow.find_by(
      type_id: request_type.id,
      old_status_id: old_id,
      new_status_id: new_id,
      role_id: role_ids[role_name],
      assignee: false,
      author: false
    )

    if existing
      log_result(results, :skipped, "Workflow #{role_name}: #{old_name}->#{new_name}")
    else
      Workflow.create!(
        type_id: request_type.id,
        old_status_id: old_id,
        new_status_id: new_id,
        role_id: role_ids[role_name],
        assignee: false,
        author: false
      )
      log_result(results, :created, "Workflow #{role_name}: #{old_name}->#{new_name}")
    end
  end
end

# Also add self-transitions (same old/new status) for all roles - OP convention
# so that the status is always available in the dropdown
[role_ids["Approver"], role_ids["AI Agent"]].each do |rid|
  role_name = role_ids.key(rid)
  status_ids.values.uniq.each do |sid|
    existing = Workflow.find_by(type_id: request_type.id, old_status_id: sid, new_status_id: sid, role_id: rid)
    unless existing
      Workflow.create!(type_id: request_type.id, old_status_id: sid, new_status_id: sid, role_id: rid, assignee: false, author: false)
      log_result(results, :created, "Workflow self-transition #{role_name}: status #{sid}->#{sid}")
    end
  end
end

# ============================================================
# 9. Create Custom Actions (EE, unlocked)
# ============================================================
# CustomAction: name, actions (serialized YAML), description, position
# conditions via habtm: status_conditions, role_conditions, type_conditions, project_conditions

# Helper to build the actions array for a status transition
# CustomAction.actions is serialized via CustomActions::Actions::Serializer
# which expects an array of CustomActions::Actions::Base subclass instances
def build_status_actions(status_id)
  [CustomActions::Actions::Status.new([status_id.to_s])]
end

custom_actions_config = [
  {
    name: "Approve Request",
    description: "Transition a request to Approved status, triggering the AI agent",
    target_status: "Approved",
    condition_statuses: ["Requested", "Pending Approval"],
    condition_roles: ["Approver"],
    condition_types: ["Request"],
    condition_projects: nil  # nil = all projects where the type exists
  },
  {
    name: "Reject Request",
    description: "Reject a request without action",
    target_status: "Rejected",
    condition_statuses: ["Requested", "Pending Approval", "In Progress (AI)", "In QA"],
    condition_roles: ["Approver"],
    condition_types: ["Request"],
    condition_projects: nil
  },
  {
    name: "Deploy",
    description: "Deploy the AI-completed work to production (human launch gate)",
    target_status: "Deployed",
    condition_statuses: ["Ready to Launch"],
    condition_roles: ["Approver"],
    condition_types: ["Request"],
    condition_projects: nil
  }
]

custom_actions_config.each do |ca_cfg|
  ca = CustomAction.find_by(name: ca_cfg[:name])
  if ca
    log_result(results, :skipped, "CustomAction '#{ca_cfg[:name]}' (id=#{ca.id})")
  else
    ca = CustomAction.create!(
      name: ca_cfg[:name],
      description: ca_cfg[:description],
      actions: build_status_actions(status_ids[ca_cfg[:target_status]]),
      position: CustomAction.maximum(:position).to_i + 1
    )

    # Add conditions
    ca_cfg[:condition_statuses].each do |sname|
      ca.status_conditions << Status.find_by(name: sname) if status_ids[sname]
    end
    ca_cfg[:condition_roles].each do |rname|
      ca.role_conditions << Role.find_by(name: rname) if role_ids[rname]
    end
    ca_cfg[:condition_types].each do |tname|
      ca.type_conditions << Type.find_by(name: tname)
    end
    # project_conditions: leave empty = applies to all projects with that type

    log_result(results, :created, "CustomAction '#{ca_cfg[:name]}' (id=#{ca.id}) -> #{ca_cfg[:target_status]}")
  end
end

# ============================================================
# 10. Set default status for Request type creation
# ============================================================
# The portal will create WPs with status=Requested explicitly,
# but let's make sure Status.default is still "Not Started" (don't change global default)
# We handle this in the plugin's CreateRequestService instead.

# ============================================================
# Summary
# ============================================================
puts "\n" + "=" * 60
puts "PHASE 1 COMPLETE"
puts "=" * 60
puts "Created: #{results[:created].size}"
puts "Skipped: #{results[:skipped].size}"
puts "Errors:  #{results[:errors].size}"
puts "\nKey IDs:"
puts "  Project: #{project.id} (identifier: requests)"
puts "  Type: #{request_type.id} (Request)"
puts "  Status IDs: #{status_ids.inspect}"
puts "  Role IDs: #{role_ids.inspect}"
puts "  AI User ID: #{ai_user.id}"
if existing_token
  puts "  AI Token ID: #{existing_token.id} (existing, value not shown)"
else
  # The token value was printed in the created log above
  puts "  AI Token ID: #{Token::API.where(user_id: ai_user.id).first.id} (newly created — see [CREATED] log above for value)"
end
puts "=" * 60