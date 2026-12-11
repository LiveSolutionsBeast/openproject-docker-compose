#!/usr/bin/env ruby
# frozen_string_literal: true

# Re-run the lag-audit after deployment. Connects to the running web container.
# Usage: scripts/audit-lag-changes.rb

require "csv"
require "date"

container = ENV.fetch("OP_CONTAINER", "openproject-web-1")
script = <<~RUBY
  require "csv"

  module OpenProject::Livesolutions::Patches
    module AllDaysLagPatch
      def lag(predecessor_date, successor_date)
        return nil unless predecessor_date && successor_date
        (successor_date - predecessor_date - 1).to_i
      end

      def with_lag(date, lag)
        return nil unless date
        date + (lag || 0).days + 1.day
      end
    end

    module RelationLagPatch
      def successor_soonest_start
        if follows? && predecessor_date
          days = WorkPackages::Shared::Days.for(successor)
          days.with_lag(predecessor_date, lag)
        end
      end
    end
  end

  WorkPackages::Shared::AllDays.prepend OpenProject::Livesolutions::Patches::AllDaysLagPatch
  Relation.prepend OpenProject::Livesolutions::Patches::RelationLagPatch
  WorkPackages::Shared::WorkingDays.clear_cache

  relations = Relation.where(relation_type: "follows").where.not(lag: [nil, 0]).includes(:from, :to)
  affected = []
  relations.each do |relation|
    predecessor = relation.to
    successor = relation.from
    next unless predecessor && successor
    next unless predecessor.due_date || predecessor.start_date

    predecessor_date = predecessor.due_date || predecessor.start_date
    old_days = WorkPackages::Shared::WorkingDays.new
    old_raw = old_days.with_lag(predecessor_date, relation.lag)
    old_snapped = WorkPackages::Shared::Days.for(successor).soonest_working_day(old_raw)
    new_days = WorkPackages::Shared::Days.for(successor)
    new_raw = new_days.with_lag(predecessor_date, relation.lag)
    new_snapped = new_days.soonest_working_day(new_raw)

    affected << {
      relation_id: relation.id,
      project_id: successor.project_id,
      project_name: successor.project.name,
      predecessor_id: predecessor.id,
      predecessor_subject: predecessor.subject,
      predecessor_due: predecessor_date,
      successor_id: successor.id,
      successor_subject: successor.subject,
      successor_current_start: successor.start_date,
      successor_current_due: successor.due_date,
      successor_ignore: successor.ignore_non_working_days,
      lag: relation.lag,
      old_soonest_start: old_snapped,
      new_soonest_start: new_snapped,
      shift_days: (new_snapped - old_snapped).to_i
    }
  end

  csv = CSV.generate do |csv|
    csv << %w[relation_id project_id project_name predecessor_id predecessor_subject predecessor_due successor_id successor_subject successor_current_start successor_current_due successor_ignore lag old_soonest_start new_soonest_start shift_days status]
    affected.each do |r|
      status = r[:old_soonest_start] == r[:new_soonest_start] ? "no_change" : "would_shift"
      csv << [r[:relation_id], r[:project_id], r[:project_name], r[:predecessor_id], r[:predecessor_subject], r[:predecessor_due], r[:successor_id], r[:successor_subject], r[:successor_current_start], r[:successor_current_due], r[:successor_ignore], r[:lag], r[:old_soonest_start], r[:new_soonest_start], r[:shift_days], status]
    end
  end
  puts csv
RUBY

cmd = "docker exec #{container} bash -c 'RAILS_ENV=production bundle exec rails runner -e #{script.inspect}'"
puts "Running audit in container #{container}..."
puts `#{cmd}`
