require 'json'
require 'securerandom'

module Stopwatch
  # A user's running timer. Stored as JSON in the user's preferences:
  #   started_at     - when time was last saved into the time entry (nil when stopped)
  #   time_entry_id  - the time entry the timer adds to
  #   session_hours  - hours already added since the timer was started, for the maximum timer length
  #   tick_token     - identifies this start's chain of server-side saves (StopwatchTimerTickJob)
  #   session_started_at - when the timer was started (started_at moves forward with every save)
  #   notified       - push notifications already sent for this run (Stopwatch::Notices)
  class Timer
    class HourFormatter
      include ApplicationHelper

      def initialize(s)
        @s = s
      end

      def html_hours
        super format_hours
      end

      def format_hours
        super @s
      end
    end

    attr_reader :user

    def initialize(user)
      @user = user
    end

    def running?
      data[:started_at].present?
    end

    # Starts the timer on time_entry. If a timer is already running (e.g. after a double click), its
    # time is saved and the timer moves to the new entry, instead of failing.
    def start(time_entry = nil)
      token = SecureRandom.hex(8)
      locked do
        apply_elapsed_time(stop: true) if running?
        data[:started_at] = Time.now.to_i
        data[:session_hours] = 0.0
        data[:time_entry_id] = time_entry&.id
        data[:tick_token] = token
        data[:session_started_at] = data[:started_at]
        data[:notified] = []
        data[:ticked_at] = Time.now.to_i
        save
      end
      # Keep saving the time on the server every minute while it runs, and send notices due before the first save
      StopwatchTimerTickJob.schedule(user.id, token)
      StopwatchNoticeJob.schedule_upcoming(self)
    end

    def stop
      update stop: true
    end

    # Stops the timer for someone else (e.g. a manager on the running timers page).
    # at:  when the timer should have stopped, e.g. when the person actually left. Hours logged after
    #      that are taken back off the entry. Must be between the start and now; nil means now.
    # by:  the user stopping it; noted in the entry's comment.
    # Returns the hours this timer session ends up with, or nil if the timer wasn't running.
    def stop_for(at: nil, by: nil)
      locked do
        return nil unless running?

        started = session_started_at
        total = session_hours # before saving, so a timer at its limit is trimmed correctly too
        apply_elapsed_time(stop: true)
        save

        entry = time_entry # fresh copy, after the elapsed time was saved
        keep = total
        stopped_at = Time.now
        if entry && at && started
          stopped_at = Time.at(at.to_i.clamp(started.to_i, Time.now.to_i))
          keep = [(stopped_at - started).to_f / 1.hour, total].min
          excess = total - keep
          entry.update_columns(hours: [entry.read_attribute(:hours).to_f - excess, 0].max) if excess.positive?
        end

        if entry && by && by != user
          Notices.stopped_by(user, by, entry)
          # The user's time zone, or the server's local time for a user without one (as Redmine shows times)
          note = I18n.t(:text_stopwatch_timer_stopped_by, name: by.name,
                        time: user.convert_time_to_user_timezone(stopped_at).strftime('%Y-%m-%d %H:%M'))
          entry.update_columns(comments: [entry.comments.to_s.presence, note].compact.join(' ').truncate(1024))
        end

        Rails.logger.info "[Stopwatch] Timer for user ##{user.id} stopped by #{by ? "user ##{by.id}" : 'system'}, #{keep.round(2)}h kept"
        keep
      end
    end

    # When this timer was started, or nil for timers started before the start time was recorded
    def session_started_at
      ts = data[:session_started_at]
      ts.present? ? Time.at(ts.to_i) : nil
    end

    # Hours this timer has run since it was started (saved plus unsaved, never beyond the limit)
    def session_hours
      data[:session_hours].to_f + unsaved_hours
    end

    # Saves the time elapsed since the last save into the time entry, then stops the timer
    # (stop: true) or keeps it running from now. The timer record is locked meanwhile, so two requests
    # at the same moment (e.g. two open tabs) can't add the same time twice. Once a timer reaches the
    # maximum timer length it is stopped at the limit and the entry's comment says so.
    def update(stop: false)
      stopped = locked do
        if running?
          apply_elapsed_time(stop: stop)
          save
          @auto_stopped
        end
      end
      Notices.auto_stopped(user, time_entry, stopped) if stopped
    end

    # Records push notifications as sent for this run. Returns the keys not sent before (none once the timer
    # has stopped), so each goes once even with several processes checking.
    def mark_notices(keys)
      locked do
        next [] unless running?

        sent = Array(data[:notified])
        fresh = keys - sent
        if fresh.any?
          data[:notified] = sent + fresh
          save
        end
        fresh
      end
    end

    def tick_token
      data[:tick_token]
    end

    # Push notices already sent for this run (Stopwatch::Notices)
    def notices_sent
      Array(data[:notified])
    end

    # The server-side saves (StopwatchTimerTickJob) note when they last ran. Pending jobs are lost when Redmine
    # restarts with the in-process job runner, so a page asking for the timer (an open tab checks every minute)
    # starts them again when they haven't run for a while. The new token stops any chain still alive.
    STALE_TICKS = 3.minutes

    def ticked!
      locked do
        next unless running?

        data[:ticked_at] = Time.now.to_i
        save
      end
    end

    def ensure_ticking
      return unless running? && (data[:ticked_at].nil? || Time.at(data[:ticked_at].to_i) < STALE_TICKS.ago)

      token = SecureRandom.hex(8)
      revived = locked do
        next false unless running? && (data[:ticked_at].nil? || Time.at(data[:ticked_at].to_i) < STALE_TICKS.ago)

        data[:tick_token] = token
        data[:ticked_at] = Time.now.to_i
        save
      end
      return unless revived

      Rails.logger.info "[Stopwatch] Server-side saves restarted for user ##{user.id}'s timer"
      StopwatchTimerTickJob.schedule(user.id, token)
    end

    # When this timer stops for closing time: closing time on the day it was started, if it was started
    # before then. A timer started after closing (overtime) has none; the maximum length still applies.
    def closes_at
      start = data[:session_started_at] || data[:started_at]
      return nil unless start

      started = Time.at(start.to_i)
      closing = Stopwatch.closing_time_on(started, user)
      closing if closing && started < closing
    end

    # True when the running timer has reached closing time and should be stopped
    def past_closing?
      return false unless running?

      closing = closes_at
      closing.present? && Time.now >= closing
    end

    # True when the running timer has reached the maximum timer length and should be stopped
    def over_limit?
      max = Stopwatch.max_timer_hours
      running? && max.present? && data[:session_hours].to_f + (runtime_hours || 0) >= max
    end

    # Hours to display: what's saved on the entry plus the running time (never beyond the limit)
    def time_spent
      h = unsaved_hours
      if e = time_entry
        h += e.hours
      end
      h
    end

    # What the page shows about the timer (see stopwatch.js). hours, stops_at and issue let the phone
    # timer bar count up between checks and say what is being timed.
    def to_json
      spent = time_spent
      formatter = HourFormatter.new(spent)
      entry = time_entry
      {
        time_entry_id: time_entry_id,
        time_spent: formatter.format_hours,
        html_time_spent: formatter.html_hours,
        hours: spent.round(4),
        running: running?,
        stops_at: stops_at&.to_i,
        issue_id: entry&.issue_id,
        issue: issue_summary(entry),
        project: entry&.project&.name,
        budget: budget_summary(entry)
      }.to_json
    end

    # When the running timer will stop by itself: closing time or the maximum timer length, whichever
    # comes first. nil when it isn't running or nothing will stop it.
    def stops_at
      return nil unless running?

      times = [closes_at]
      if (max = Stopwatch.max_timer_hours)
        left = [max - data[:session_hours].to_f, 0].max
        times << Time.at(data[:started_at].to_i) + (left * 1.hour)
      end
      times.compact.min
    end

    def save
      user.pref[:current_timer] = data.to_json
      user.pref.save
    end

    def time_entry_id
      data[:time_entry_id]
    end

    def time_entry
      TimeEntry.find_by_id(time_entry_id)
    end

    # Running time not yet saved into the entry, limited by the maximum timer length and by closing time
    def unsaved_hours
      hours = runtime_hours || 0
      max = Stopwatch.max_timer_hours
      hours = [hours, [max - data[:session_hours].to_f, 0].max].min if max
      closing = closes_at
      if closing && data[:started_at]
        hours = [hours, [(closing.to_i - data[:started_at].to_i).to_f / 1.hour, 0].max].min
      end
      hours
    end

    private

    # The timed issue's number and subject, if the user can still see it
    def issue_summary(entry)
      issue = entry&.issue
      return nil unless issue&.visible?(user)

      { id: issue.id, subject: issue.subject }
    end

    # How much of the timed issue's estimate is used, when the running-out-of-time warning is on: the phone timer
    # bar turns amber (low) or red (over)
    def budget_summary(entry)
      issue = entry&.issue
      running = unsaved_hours
      return nil unless running? && issue&.visible?(user) && (percent = Notices.budget_percent(issue, running))

      { percent: percent.round, state: Notices.budget_state(issue, running) }
    end

    def data
      @data ||= (t = user.pref[:current_timer]) ? JSON.parse(t).symbolize_keys : {}
    end

    # Runs the block with the user's preference row locked, after re-reading the saved timer
    def locked
      pref = user.pref
      pref.save! if pref.new_record?
      # Locking refuses a record with unsaved changes. Reading the preferences can mark them changed
      # when their stored YAML was written differently (e.g. "1,5" vs '1,5' by an older Ruby), though
      # nothing changed; the lock re-reads the row anyway, so start from the saved copy.
      pref.reload if pref.has_changes_to_save?
      pref.with_lock do
        @data = nil
        yield
      end
    end


    def apply_elapsed_time(stop:)
      hours = unsaved_hours
      capped = over_limit?
      closed = !capped && past_closing?
      @auto_stopped = capped ? :limit : (closed ? :closing : nil)
      entry = time_entry

      if entry && (hours.positive? || capped || closed)
        attributes = {}
        attributes[:hours] = entry.read_attribute(:hours).to_f + hours if hours.positive?
        attributes[:comments] = capped_comment(entry) if capped
        attributes[:comments] = closing_comment(entry) if closed
        entry.update_columns(attributes) if attributes.any?
      end

      if stop || capped || closed
        Rails.logger.info "[Stopwatch] Timer for user ##{user.id} stopped at the #{Stopwatch.max_timer_hours}h limit" if capped
        Rails.logger.info "[Stopwatch] Timer for user ##{user.id} stopped at closing time" if closed
        data[:started_at] = nil
        data[:session_hours] = 0.0
        data[:session_started_at] = nil
      else
        data[:started_at] = Time.now.to_i
        data[:session_hours] = data[:session_hours].to_f + hours
      end
    end

    # Notes on the entry that the timer hit the limit, so someone can correct the hours
    def capped_comment(entry)
      note = I18n.t(:text_stopwatch_timer_capped, hours: Stopwatch.max_timer_hours.to_s.sub(/\.0\z/, ''))
      comments = entry.comments.to_s
      return comments if comments.include?(note)

      [comments.presence, note].compact.join(' ').truncate(1024)
    end

    # Notes on the entry that the timer stopped at closing time
    def closing_comment(entry)
      hour, minute = Stopwatch.stop_time
      note = I18n.t(:text_stopwatch_timer_closed, time: format('%02d:%02d', hour, minute))
      comments = entry.comments.to_s
      return comments if comments.include?(note)

      [comments.presence, note].compact.join(' ').truncate(1024)
    end

    def runtime_hours
      if start = data[:started_at]
        runtime = Time.now.to_i - start
        return runtime.to_f / 1.hour
      end
    end
  end
end
