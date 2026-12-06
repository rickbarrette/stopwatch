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
    TTL = { 'heads-up' => 10.minutes, 'budget' => 30.minutes, 'overtime' => 1.hour, 'stopped' => 2.hours, 'job' => 1.hour }.freeze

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
      if (budget = JobBudget.for(timer))
        # Everyone timing the job uses it up: two people get there twice as fast
        times["low-#{budget.issue.id}"] = budget.reaches(Stopwatch.warn_percent, now)
        times["over-#{budget.issue.id}"] = budget.reaches(100, now)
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
      add_budget(due, timer, entry)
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

    def self.add_budget(due, timer, entry)
      budget = JobBudget.for(timer)
      state = budget&.state
      return unless state

      issue = budget.issue
      user = timer.user
      title = state == :over ? :text_stopwatch_push_over : :text_stopwatch_push_low
      body = budget_body(budget, budget.others)
      due["#{state}-#{issue.id}"] = lambda {
        push(user, "budget-#{issue.id}", [title, { id: issue.id }], entry, body: body)
        notify_assignee(budget, state, user)
      }
      # Over the estimate already: the "running out" warning would only repeat it
      due["low-#{issue.id}"] ||= -> {} if state == :over
    end

    # "Subject: 1.60 of 2.00 used (80%)." plus who else is on it (people: the others the reader should hear about)
    def self.budget_body(budget, people)
      args = { subject: budget.issue.subject, spent: hours_text(budget.spent), estimated: hours_text(budget.estimated),
               percent: budget.percent.round }
      body = [[:text_stopwatch_push_budget_body, args]]
      body << [:text_stopwatch_push_budget_others, { names: people.map(&:name).to_sentence }] if people.any?
      body
    end

    # The issue's assignee (each member, for a group) hears once per job that it's running out of time or over,
    # whoever's timer noticed first, unless they are timing it themselves (they got their own warning).
    # Remembered in the assignee's preferences with the estimate, so a raised estimate warns again.
    def self.notify_assignee(budget, state, noticed_by)
      issue = budget.issue
      assignee = issue.assigned_to
      return unless assignee

      timing = [noticed_by, *budget.others]
      people = assignee.is_a?(Group) ? assignee.users.active.to_a : [assignee]
      people.each do |person|
        next if timing.include?(person) || !person.active? || !issue.visible?(person)
        next unless first_job_notice?(person, "#{issue.id}-#{state}-#{budget.estimated}")

        title = state == :over ? :text_stopwatch_push_job_over : :text_stopwatch_push_job_low
        push(person, "job-#{issue.id}", [title, { id: issue.id }], nil, body: budget_body(budget, timing),
                                                                       url: "#{Redmine::Utils.relative_url_root}/issues/#{issue.id}")
      end
    end

    # Records a job notice for person; false when they had it already
    def self.first_job_notice?(person, key)
      pref = person.pref
      pref.save! if pref.new_record?
      pref.with_lock do
        sent = Array(pref[:stopwatch_job_notices])
        next false if sent.include?(key)

        pref[:stopwatch_job_notices] = (sent + [key]).last(200)
        pref.save!
        true
      end
    end

    # title and body are a locale key, or [key, arguments]
    # entry: the time entry the notice is about, for the link (or give url)
    def self.push(user, tag, title, entry, body:, url: nil)
      ::I18n.with_locale(locale_for(user)) do
        Redmine::Hook.call_hook(:pwa_push, user: user, title: translate(title), body: translate(body),
                                           url: url || url_for(entry), tag: "stopwatch-#{tag}",
                                           ttl: TTL[tag.sub(/-\d+\z/, '')]&.to_i)
      end
    rescue StandardError => e
      Rails.logger.error "[Stopwatch] Push for user ##{user&.id} failed: #{e.class}: #{e.message}"
    end

    # A locale key, [key, arguments], or a list of those (joined into one text)
    def self.translate(spec)
      return spec.map { |part| translate(part) }.join(' ') if spec.is_a?(Array) && spec.first.is_a?(Array)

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
                         :hours_text, :number, :time_text, :closing_text, :budget_body,
                         :notify_assignee, :first_job_notice?
  end
end
