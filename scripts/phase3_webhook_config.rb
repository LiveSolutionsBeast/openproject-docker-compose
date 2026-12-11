# frozen_string_literal: true

# Configure outgoing webhook for the request-portal flow.
# Idempotent: if the webhook already exists, update it; otherwise create it.

requests_project = Project.find_by(identifier: "requests")
unless requests_project
  abort "ERROR: 'requests' project not found. Run phase1_config.rb first."
end

# The webhook URL targets n8n via the cloudflared tunnel (public hostname).
# webhooks.livesolutionsnow.com routes to n8n:5678 via cloudflared config.
# Using the public URL avoids SSRF allowlist issues entirely (public DNS).
# Alternatively, the internal Docker URL http://n8n:5678/webhook/request-approved
# works with the SSRF allowlist we just set.
webhook_url = "http://n8n:5678/webhook/request-approved"

webhook = Webhooks::Webhook.find_or_initialize_by(name: "Request Approval → AI Agent")
webhook.url = webhook_url
webhook.description = "Triggers the AI agent when a request is approved in the Requests project."
webhook.enabled = true
webhook.all_projects = false

if webhook.save
  puts "Webhook saved: id=#{webhook.id} name=#{webhook.name} url=#{webhook.url}"

  # Set events: work_package:updated (fires on status changes, edits, etc.)
  # The n8n workflow filters on status == "Approved".
  # The FK column is webhooks_webhook_id (not webhook_id).
  Webhooks::Event.where(webhooks_webhook_id: webhook.id).destroy_all
  Webhooks::Event.create!(webhooks_webhook_id: webhook.id, name: "work_package:updated")
  puts "Event set: work_package:updated"

  # Scope to the Requests project only
  Webhooks::Project.where(webhooks_webhook_id: webhook.id).destroy_all
  Webhooks::Project.create!(webhooks_webhook_id: webhook.id, project_id: requests_project.id)
  puts "Scoped to project: #{requests_project.name} (id=#{requests_project.id})"
else
  puts "ERROR: Could not save webhook: #{webhook.errors.full_messages.join(', ')}"
end

# Also create the Deploy webhook (fires when status changes to Deployed)
deploy_webhook = Webhooks::Webhook.find_or_initialize_by(name: "Request Deploy → Upgrade")
deploy_webhook.url = "http://n8n:5678/webhook/request-deployed"
deploy_webhook.description = "Triggers the deploy pipeline when a request is deployed in the Requests project."
deploy_webhook.enabled = true
deploy_webhook.all_projects = false

if deploy_webhook.save
  puts "Deploy webhook saved: id=#{deploy_webhook.id} name=#{deploy_webhook.name} url=#{deploy_webhook.url}"
  deploy_webhook.events.destroy_all
  Webhooks::Event.create!(webhooks_webhook_id: deploy_webhook.id, name: "work_package:updated")
  puts "Deploy event set: work_package:updated"
  Webhooks::Project.where(webhooks_webhook_id: deploy_webhook.id).destroy_all
  Webhooks::Project.create!(webhooks_webhook_id: deploy_webhook.id, project_id: requests_project.id)
  puts "Deploy scoped to project: #{requests_project.name}"
else
  puts "ERROR: Could not save deploy webhook: #{deploy_webhook.errors.full_messages.join(', ')}"
end

puts ""
puts "=== Webhook configuration complete ==="
puts "Both webhooks fire on work_package:updated, scoped to the Requests project."
puts "The n8n workflows filter on status == Approved / Deployed respectively."