require File.expand_path('../../test_helper', __FILE__)

class TimerTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  fixtures :users, :user_preferences, :time_entries

  setup do
    # Redmine's test environment runs jobs inline; these tests check what gets queued
    @old_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :test
    @user = User.find 1
    @timer = Stopwatch::Timer.new @user
    @time_entry = TimeEntry.last
    @time_entry.update_column :comments, 'work'
    Setting.plugin_stopwatch = Setting.plugin_stopwatch.merge('max_timer_hours' => '10')
  end

  teardown do
    ActiveJob::Base.queue_adapter = @old_adapter
  end

  # The timer re-reads its saved state under a lock, so always look at the current data
  def data
    @timer.send :data
  end

  # Pretend the timer was last saved `ago` seconds ago
  def started(ago)
    data[:started_at] = ago.ago.to_i
    @timer.save
  end

  test "should know wether its running" do
    refute @timer.running?
    data[:started_at] = 5.minutes.ago
    assert @timer.running?
  end

  test "should start timer" do
    assert_nil data[:started_at]
    @timer.start @time_entry
    assert data[:started_at].present?
    assert_equal @time_entry.id, data[:time_entry_id]
  end

  test "should stop timer and update time entry" do
    hours = @time_entry.hours
    @timer.start @time_entry
    started 1.hour
    @timer.stop

    @time_entry.reload
    assert_equal hours + 1, @time_entry.hours
    refute @timer.running?
  end

  test "should update time entry" do
    hours = @time_entry.hours
    @timer.start @time_entry
    started 1.hour
    @timer.update

    @time_entry.reload
    assert_equal hours + 1, @time_entry.hours
    assert @timer.running?
  end

  test "should save and restore" do
    hours = @time_entry.hours
    @timer.start @time_entry
    started 1.hour

    timer = Stopwatch::Timer.new User.find(@user.id)
    assert timer.running?
    timer.stop

    @time_entry.reload
    assert_equal hours + 1, @time_entry.hours
  end

  test "should not add the same time twice when updated twice" do
    hours = @time_entry.hours
    @timer.start @time_entry
    started 1.hour

    # e.g. two open tabs checking the timer at the same moment
    other_tab = Stopwatch::Timer.new User.find(@user.id)
    @timer.update
    other_tab.update

    @time_entry.reload
    assert_in_delta hours + 1, @time_entry.hours, 0.01
  end

  test "should stop a forgotten timer at the limit and flag the entry" do
    Setting.plugin_stopwatch = Setting.plugin_stopwatch.merge('max_timer_hours' => '2')
    hours = @time_entry.hours
    @timer.start @time_entry
    started 60.hours # left running over a weekend
    @timer.stop

    @time_entry.reload
    assert_equal hours + 2, @time_entry.hours
    assert_includes @time_entry.comments, 'work'
    assert_includes @time_entry.comments, '2 hour limit'
    refute @timer.running?
  end

  test "should count earlier saves toward the limit" do
    Setting.plugin_stopwatch = Setting.plugin_stopwatch.merge('max_timer_hours' => '2')
    hours = @time_entry.hours
    @timer.start @time_entry
    started 90.minutes
    @timer.update
    assert @timer.running?

    started 1.hour
    @timer.update

    @time_entry.reload
    assert_in_delta hours + 2, @time_entry.hours, 0.01
    refute @timer.running?
  end

  test "should not limit timers when the limit is blank" do
    Setting.plugin_stopwatch = Setting.plugin_stopwatch.merge('max_timer_hours' => '')
    hours = @time_entry.hours
    @timer.start @time_entry
    started 30.hours
    @timer.stop

    @time_entry.reload
    assert_in_delta hours + 30, @time_entry.hours, 0.01
  end

  test "starting again moves the timer instead of failing" do
    other_entry = TimeEntry.where.not(id: @time_entry.id).first
    hours = @time_entry.hours
    @timer.start @time_entry
    started 1.hour

    @timer.start other_entry # e.g. a double click, or starting another entry

    assert_equal other_entry.id, data[:time_entry_id]
    assert_in_delta hours + 1, @time_entry.reload.hours, 0.01
  end

  test "should schedule server-side saves while running" do
    assert_enqueued_with(job: StopwatchTimerTickJob) do
      @timer.start @time_entry
    end
  end

  test "tick job saves the time and schedules the next tick" do
    hours = @time_entry.hours
    @timer.start @time_entry
    started 1.hour
    token = data[:tick_token]

    clear_enqueued_jobs
    assert_enqueued_with(job: StopwatchTimerTickJob, args: [@user.id, token]) do
      StopwatchTimerTickJob.perform_now(@user.id, token)
    end
    assert_in_delta hours + 1, @time_entry.reload.hours, 0.01
  end

  test "tick job from an earlier start does nothing" do
    hours = @time_entry.hours
    @timer.start @time_entry
    started 1.hour

    clear_enqueued_jobs
    StopwatchTimerTickJob.perform_now(@user.id, 'old-token')
    assert_no_enqueued_jobs
    assert_equal hours, @time_entry.reload.hours
  end

  test "stop_for trims hours logged after the chosen stop time" do
    hours = @time_entry.hours
    @timer.start @time_entry
    data[:started_at] = data[:session_started_at] = 3.hours.ago.to_i
    @timer.save
    @timer.update # saves the 3 hours, as the server does every minute

    kept = @timer.stop_for(at: 2.hours.ago, by: User.find(2))

    assert_in_delta 1.0, kept, 0.01
    assert_in_delta hours + 1, @time_entry.reload.hours, 0.01
    assert_includes @time_entry.comments, 'Timer stopped by'
    refute Stopwatch::Timer.new(User.find(@user.id)).running?
  end

  test "stop_for never moves the stop time outside the run" do
    hours = @time_entry.hours
    @timer.start @time_entry
    data[:started_at] = data[:session_started_at] = 1.hour.ago.to_i
    @timer.save

    @timer.stop_for(at: 1.day.from_now) # later than now: stops now

    assert_in_delta hours + 1, @time_entry.reload.hours, 0.01
  end

  test "stop_for by the owner adds no note" do
    @timer.start @time_entry
    @timer.stop_for(by: @user)
    refute_includes @time_entry.reload.comments.to_s, 'Timer stopped by'
  end

  # Closing time: timers started before closing stop at it; timers started after closing are overtime
  def closing_today(hour = 17)
    if (zone = @user.time_zone)
      now = Time.now.in_time_zone(zone)
      zone.local(now.year, now.month, now.day, hour, 0)
    else
      now = Time.now
      Time.local(now.year, now.month, now.day, hour, 0)
    end
  end

  test "timer started before closing stops at closing time" do
    Setting.plugin_stopwatch = Setting.plugin_stopwatch.merge('stop_time' => '17:00')
    hours = @time_entry.hours
    travel_to(closing_today - 2.hours) { @timer.start @time_entry }
    travel_to(closing_today + 3.hours) { @timer.update }

    @time_entry.reload
    assert_in_delta hours + 2, @time_entry.hours, 0.01
    refute @timer.running?
    assert_includes @time_entry.comments, '17:00'
  ensure
    Setting.plugin_stopwatch = Setting.plugin_stopwatch.merge('stop_time' => '')
  end

  test "timer started after closing keeps running" do
    Setting.plugin_stopwatch = Setting.plugin_stopwatch.merge('stop_time' => '17:00')
    hours = @time_entry.hours
    travel_to(closing_today + 1.hour) { @timer.start @time_entry }
    travel_to(closing_today + 3.hours) { @timer.update }

    @time_entry.reload
    assert_in_delta hours + 2, @time_entry.hours, 0.01
    assert @timer.running?
    assert_equal 'work', @time_entry.comments
  ensure
    Setting.plugin_stopwatch = Setting.plugin_stopwatch.merge('stop_time' => '')
  end

  # Redmine treats a user without a time zone as the server's local time (User#today), not UTC
  test "closing time without a user time zone is in the server's local time" do
    Setting.plugin_stopwatch = Setting.plugin_stopwatch.merge('stop_time' => '17:00')
    @user.pref.update!(time_zone: '')
    user = User.find(@user.id)
    assert_nil user.time_zone

    closing = Stopwatch.closing_time_on(Time.now, user)
    assert_equal [17, 0], [closing.getlocal.hour, closing.getlocal.min]
    assert_equal Time.now.to_date, closing.getlocal.to_date
  ensure
    Setting.plugin_stopwatch = Setting.plugin_stopwatch.merge('stop_time' => '')
  end

  # stops_at: when the phone timer bar stops counting up
  test "stops_at is the closing time when that comes before the limit" do
    Setting.plugin_stopwatch = Setting.plugin_stopwatch.merge('stop_time' => '17:00')
    travel_to(closing_today - 2.hours) do
      @timer.start @time_entry
      assert_equal closing_today.to_i, @timer.stops_at.to_i
    end
  ensure
    Setting.plugin_stopwatch = Setting.plugin_stopwatch.merge('stop_time' => '')
  end

  test "stops_at is the maximum timer length counted from the start" do
    travel_to(closing_today - 2.hours) do
      @timer.start @time_entry
      assert_equal (closing_today + 8.hours).to_i, @timer.stops_at.to_i
    end
  end

  test "stops_at is nil with no limit, no closing time or no running timer" do
    assert_nil @timer.stops_at
    Setting.plugin_stopwatch = Setting.plugin_stopwatch.merge('max_timer_hours' => '')
    @timer.start @time_entry
    assert_nil @timer.stops_at
  end

  test "json leaves out an issue the user can no longer see" do
    @time_entry.update_column :issue_id, Issue.find(1).id
    @timer.start @time_entry
    Issue.any_instance.stubs(:visible?).returns(false)
    json = JSON.parse(@timer.to_json)
    assert_nil json['issue']
    assert_equal Issue.find(1).id, json['issue_id']
  end

  test "json escapes markup in the issue subject, since it goes into a script tag" do
    issue = Issue.find(1)
    issue.update_column :subject, '</script><b>x</b>'
    @time_entry.update_column :issue_id, issue.id
    @timer.start @time_entry
    User.current = @user
    refute_includes @timer.to_json, '</script>'
  end
end
