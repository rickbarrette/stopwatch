module Stopwatch
  # An issue's spent time as it is right now: what's saved, plus what each running timer on it has run since
  # its last save (the server saves running timers every minute). The issue page counts up from this between
  # checks: spent_rate and total_rate are how many hours each grows per hour (one per running timer).
  class LiveSpent
    attr_reader :spent, :total, :spent_rate, :total_rate

    def initialize(issue)
      ids = issue.self_and_descendants.pluck(:id)
      timers = RunningTimers.on_issues(ids)
      on_issue = timers.select { |t| t.time_entry&.issue_id == issue.id }
      @spent = issue.spent_hours.to_f + on_issue.sum(&:unsaved_hours)
      @total = issue.total_spent_hours.to_f + timers.sum(&:unsaved_hours)
      @spent_rate = on_issue.size
      @total_rate = timers.size
    end

    def running?
      total_rate.positive?
    end

    def as_json(*)
      { spent: spent.round(4), total: total.round(4), spent_rate: spent_rate, total_rate: total_rate }
    end
  end
end
