# Live Solutions — idempotent global-role provisioning (repair pass).
#
# The auto-provisioning initializer (openproject-config/initializers/
# ls_user_provisioning.rb) grants the global role at account creation time.
# This script re-applies the same grants to accounts that were created while
# the initializer was missing (upgrade window, restored database, manual
# account creation). Safe to run any number of times.
#
# Usage (inside the web container):
#   RAILS_ENV=production bundle exec rails runner /tmp/provision-ls-global-role.rb

module LSProvision
  ROLE_NAME = 'LiveSolutions User'
  EMAIL_DOMAIN = 'livesolutionsnow.com'
  PERMISSIONS = %w[add_project view_all_principals view_user_email].freeze

  module_function

  def role
    target = GlobalRole.find_by(name: ROLE_NAME)
    if target.nil?
      target = GlobalRole.create!(name: ROLE_NAME)
      puts "created global role '#{ROLE_NAME}' id=#{target.id}"
    end

    missing = PERMISSIONS.map(&:to_sym) - target.permissions.map(&:to_sym)
    if missing.any?
      target.permissions = (target.permissions + missing).uniq
      target.save!
      puts "updated permissions on role #{target.id}: +#{missing.join(', ')}"
    end

    target
  end

  def eligible?(user)
    return false unless user.class == User
    return false if user.admin?
    return false if user.status == User.statuses[:deleted]

    user.mail.to_s.downcase.end_with?("@#{EMAIL_DOMAIN}")
  end

  def assign(user, target_role)
    member = Member.global.find_by(user_id: user.id) || Member.new(user_id: user.id, project_id: nil)
    return false if member.roles.include?(target_role)

    member.roles = (member.roles + [target_role]).uniq
    member.save!
    true
  end

  def run
    target_role = role
    granted = []
    skipped = []

    User.where("LOWER(mail) LIKE ?", "%@#{EMAIL_DOMAIN}").order(:id).each do |user|
      if eligible?(user)
        granted << user.mail if assign(user, target_role)
      else
        skipped << "#{user.mail} (admin/deleted/non-staff)"
      end
    end

    puts "role='#{target_role.name}' id=#{target_role.id} perms=#{target_role.permissions.sort.inspect}"
    puts "granted=#{granted.size} #{granted.inspect}"
    puts "skipped=#{skipped.size} #{skipped.inspect}"

    holder_count = Member.global.joins(:roles).where(roles: { id: target_role.id }).count
    puts "global_members_with_role=#{holder_count}"
    puts "PROVISION_OK"
  end
end

LSProvision.run
