module Stopwatch
  # Push notifications about someone's timer. Sent through the :pwa_push hook, which redmine_pwa answers by
  # notifying the person's phones and browsers. Without it (or for someone with no device turned on) nothing
  # listens, and nothing happens: stopwatch doesn't depend on it.
  #
  # Each notice goes once per timer run (Timer#mark_notices), except the ones about the timer stopping.
  module Notices
    # How long before an automatic stop (closing time or the maximum length) the heads-up goes
    HEADS_UP = 15.minutes
    # Running out of time only for issues estimated over this many hours
    MIN_ESTIMATE = 1.0
    # How long each kind may take to reach a phone before it's dropped rather than shown late
    TTL = { 'heads-up' => 10.minutes, 'budget' => 30.minutes, 'overtime' => 1.hour, 'stopped' => 2.hours }.freeze

    # When each notice still to come for this run is due, as { key => Time }, so StopwatchTimerTickJob can send
    # it on the second instead of at its next once-a-minute check. Times move (others log time on the issue),
    # so only the ones due before the next check are scheduled.
    def self.upcoming(timer)
      return {} unless timer.running?

      now = Time.now
      times = {}
      if (stops = timer.stops_at)
        times['heads_up'] = stops - HEADS_UP
        times['stop'] = stops # the stop itself (and its notice) happens on the next save after this
      end
      after = Stopwatch.overtime_reminder_hours
      if after && Stopwatch.stop_time && timer.closes_at.nil? && timer.session_started_at
        times['overtime'] = timer.session_started_at + after.hours
      end
      issue = timer.time_entry&.issue
      if budget_percent(issue)
        spent = issue.spent_hours.to_f + timer.unsaved_hours
        estimated = issue.estimated_hours.to_f
        times["low-#{issue.id}"] = now + ((estimated * Stopwatch.warn_percent / 100) - spent).hours
        times["over-#{issue.id}"] = now + (estimated - spent).hours
      end
      sent = timer.notices_sent
      times.reject { |key, time| sent.include?(key) || time <= now }
    end

    # Called every minute for a running timer, and at the moment a notice is due (StopwatchTimerTickJob)
    def self.check(timer)
      return unless timer.running?

      entry = timer.time_entry
      due = {}
      add_heads_up(due, timer, entry)
      add_overtime(due, timer, entry)
      add_budget(due, entry)
      return if due.empty?

      timer.mark_notices(due.keys).each { |key| due[key].call }
    end

    # The timer stopped by itself: reason is :closing or :limit
    def self.auto_stopped(user, entry, reason)
      if reason == :limit
        push(user, 'stopped', :text_stopwatch_push_stopped, entry,
             body: [:text_stopwatch_push_stopped_limit, { what: what(entry), hours: number(Stopwatch.max_timer_hours) }])
      else
        push(user, 'stopped', :text_stopwatch_push_stopped, entry,
             body: [:text_stopwatch_push_stopped_closing, { what: what(entry), time: closing_text }])
      end
    end

    # Someone else stopped the timer (the running timers page)
    def self.stopped_by(user, by, entry)
      push(user, 'stopped', :text_stopwatch_push_stopped, entry,
           body: [:text_stopwatch_push_stopped_by, { name: by.name, what: what(entry) }])
    end

    # Running out of time, or over the estimate, for the issue being timed: :low, :over or nil.
    # running: hours of the timer not yet saved into the entry.
    def self.budget_state(issue, running = 0)
      percent = budget_percent(issue, running)
      return nil unless percent

      if percent >= 100 then :over
      elsif percent >= Stopwatch.warn_percent then :low
      end
    end

    # Percent of the issue's estimate used, when the warning is on and the issue is estimated over an hour
    def self.budget_percent(issue, running = 0)
      return nil unless issue && Stopwatch.warn_percent

      estimated = issue.estimated_hours.to_f
      return nil unless estimated > MIN_ESTIMATE

      (issue.spent_hours.to_f + running) * 100 / estimated
    end

    def self.add_heads_up(due, timer, entry)
      stops = timer.stops_at
      return unless stops && stops - Time.now <= HEADS_UP

      user = timer.user
      due['heads_up'] = lambda {
        push(user, 'heads-up', :text_stopwatch_push_heads_up, entry,
             body: [:text_stopwatch_push_heads_up_body, { what: what(entry), time: time_text(user, stops) }])
      }
    end

    # Started after closing time and still running after the reminder time
    def self.add_overtime(due, timer, entry)
      after = Stopwatch.overtime_reminder_hours
      return unless after && Stopwatch.stop_time && timer.closes_at.nil?
      return unless timer.session_started_at && Time.now - timer.session_started_at >= after.hours

      user = timer.user
      due['overtime'] = lambda {
        push(user, 'overtime', :text_stopwatch_push_overtime, entry,
             body: [:text_stopwatch_push_overtime_body, { what: what(entry), hours: number(after) }])
      }
    end

    def self.add_budget(due, entry)
      issue = entry&.issue
      state = budget_state(issue)
      return unless state

      user = entry.user
      key = "#{state}-#{issue.id}"
      title = state == :over ? :text_stopwatch_push_over : :text_stopwatch_push_low
      args = { id: issue.id, subject: issue.subject, spent: hours_text(issue.spent_hours),
               estimated: hours_text(issue.estimated_hours), percent: budget_percent(issue).round }
      due[key] = -> { push(user, "budget-#{issue.id}", [title, { id: issue.id }], entry, body: [:text_stopwatch_push_budget_body, args]) }
      # Over the estimate already: the "running out" warning would only repeat it
      due["low-#{issue.id}"] ||= -> {} if state == :over
    end

    # title and body are a locale key, or [key, arguments]
    def self.push(user, tag, title, entry, body:)
      ::I18n.with_locale(locale_for(user)) do
        Redmine::Hook.call_hook(:pwa_push, user: user, title: translate(title), body: translate(body),
                                           url: url_for(entry), tag: "stopwatch-#{tag}",
                                           ttl: TTL[tag.sub(/-\d+\z/, '')]&.to_i)
      end
    rescue StandardError => e
      Rails.logger.error "[Stopwatch] Push for user ##{user&.id} failed: #{e.class}: #{e.message}"
    end

    def self.translate(spec)
      key, args = Array(spec)
      ::I18n.t(key, **(args || {}))
    end

    def self.locale_for(user)
      lang = user.language.presence || Setting.default_language
      ::I18n.available_locales.map(&:to_s).include?(lang.to_s) ? lang : ::I18n.default_locale
    end

    # What is being timed: the issue, if the person can see it, else the project
    def self.what(entry)
      issue = entry&.issue
      if issue&.visible?(entry.user)
        "##{issue.id} #{issue.subject}"
      else
        entry&.project&.name.to_s
      end
    end

    def self.url_for(entry)
      root = Redmine::Utils.relative_url_root
      issue = entry&.issue
      issue&.visible?(entry.user) ? "#{root}/issues/#{issue.id}" : "#{root}/time_entries?user_id=me"
    end

    def self.hours_text(hours)
      Timer::HourFormatter.new(hours.to_f).format_hours
    end

    # 10.0 -> "10", 1.5 -> "1.5"
    def self.number(hours)
      hours.to_f.round(2).to_s.sub(/\.0\z/, '')
    end

    def self.time_text(user, time)
      user.convert_time_to_user_timezone(time).strftime('%H:%M')
    end

    def self.closing_text
      hour, minute = Stopwatch.stop_time
      format('%02d:%02d', hour, minute)
    end

    private_class_method :add_heads_up, :add_overtime, :add_budget, :translate, :locale_for, :what, :url_for,
                         :hours_text, :number, :time_text, :closing_text
  end
end
