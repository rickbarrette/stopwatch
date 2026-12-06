module Stopwatch
  # How much of an issue's estimate is used, counting everyone: time already saved on the issue, plus what each
  # running timer on it has run since its last save. Only when the running-out-of-time warning is on and the
  # issue is estimated over an hour (Notices::MIN_ESTIMATE); otherwise JobBudget.for returns nil.
  class JobBudget
    attr_reader :issue, :spent, :estimated, :others

    # timer: the timer asking (its owner is "me"; everyone else timing the issue is in others)
    def self.for(timer)
      issue = timer.time_entry&.issue
      return nil unless issue && Stopwatch.warn_percent

      estimated = issue.estimated_hours.to_f
      return nil unless estimated > Notices::MIN_ESTIMATE

      others = RunningTimers.on_issue(issue, except: timer.user)
      spent = issue.spent_hours.to_f + timer.unsaved_hours + others.sum(&:unsaved_hours)
      new(issue, spent, estimated, others.map(&:user))
    end

    def initialize(issue, spent, estimated, others)
      @issue = issue
      @spent = spent
      @estimated = estimated
      @others = others
    end

    def percent
      spent * 100 / estimated
    end

    # :low (the warning percent reached), :over (past the estimate) or nil
    def state
      if percent >= 100 then :over
      elsif percent >= Stopwatch.warn_percent then :low
      end
    end

    # Hours of the estimate used per hour now: one for each person timing it
    def rate
      1 + others.size
    end

    # When the job reaches percent of its estimate at the current rate
    def reaches(percent, now = Time.now)
      now + ((estimated * percent / 100.0) - spent).fdiv(rate).hours
    end
  end
end
