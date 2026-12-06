require File.expand_path('../../test_helper', __FILE__)

# Push notifications about timers, sent through the :pwa_push hook (answered by redmine_pwa when installed)
class NoticesTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  fixtures :projects, :users, :email_addresses, :user_preferences, :roles, :members, :member_roles, :trackers,
           :projects_trackers, :enabled_modules, :issue_statuses, :issues, :enumerations, :time_entries

  # Stands in for redmine_pwa: stopwatch only talks to the hook
  class Catcher < Redmine::Hook::Listener
    cattr_accessor :pushes
    self.pushes = []

    def pwa_push(context)
      self.class.pushes << context.slice(:user, :title, :body, :url, :tag, :ttl)
      nil
    end
  end

  setup do
    @old_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :test
    # Defining a listener class registers it; the teardown of an earlier test may have taken it out again
    listeners = Redmine::Hook.class_variable_get(:@@listener_classes)
    Redmine::Hook.add_listener(Catcher) unless listeners.include?(Catcher)
    Redmine::Hook.clear_listeners_instances
    Catcher.pushes = []
    @user = User.find_by_login('jsmith')
    @issue = Issue.find(1)
    @issue.time_entries.delete_all
    @issue.update_columns(estimated_hours: 2.0)
    @entry = TimeEntry.create!(project: @issue.project, issue: @issue, user: @user, author: @user,
                               spent_on: Date.today, hours: 0.5, activity: TimeEntryActivity.first)
    @settings = Setting.plugin_stopwatch
    Setting.plugin_stopwatch = @settings.merge('max_timer_hours' => '10', 'stop_time' => '', 'warn_percent' => '80',
                                               'overtime_reminder_hours' => '2')
  end

  teardown do
    Setting.plugin_stopwatch = @settings
    Redmine::Hook.class_variable_get(:@@listener_classes).delete(Catcher)
    Redmine::Hook.clear_listeners_instances
    ActiveJob::Base.queue_adapter = @old_adapter
  end

  def timer
    Stopwatch::Timer.new(User.find(@user.id))
  end

  # Starts the timer `ago` before now (as if it had been running since)
  def start(ago: 1.minute)
    t = timer
    t.start @entry
    data = t.send(:data)
    data[:started_at] = data[:session_started_at] = ago.ago.to_i
    t.save
  end

  def tick
    t = timer
    t.update
    Stopwatch::Notices.check(t)
  end

  def tags
    Catcher.pushes.map { |p| p[:tag] }
  end

  test "nothing to say about a timer well within its estimate" do
    start
    tick
    assert_empty Catcher.pushes
  end

  test "running out of time once the warning percent of the estimate is used, once per run" do
    start(ago: 70.minutes) # 0.5 + 1.17 = 1.67 of 2 hours: 83%
    tick
    tick
    assert_equal ["stopwatch-budget-#{@issue.id}"], tags
    push = Catcher.pushes.first
    assert_equal @user, push[:user]
    assert_equal "Running out of time on ##{@issue.id}", push[:title]
    assert_match(/#{Regexp.escape(@issue.subject)}: .* used \(83%\)/, push[:body])
    assert_equal "/issues/#{@issue.id}", push[:url]
  end

  test "over the estimate sends one more, and only that one when it's already over" do
    start(ago: 70.minutes)
    tick
    @entry.update_column(:hours, 2.5)
    tick
    tick
    assert_equal 2, Catcher.pushes.size
    assert_equal "Over the estimate on ##{@issue.id}", Catcher.pushes.last[:title]

    Catcher.pushes = []
    start(ago: 1.minute) # a new run on an issue already over
    tick
    assert_equal ["Over the estimate on ##{@issue.id}"], Catcher.pushes.map { |p| p[:title] }
  end

  test "no running out of time warning when it's off or the issue is estimated an hour or less" do
    start(ago: 70.minutes)
    Setting.plugin_stopwatch = Setting.plugin_stopwatch.merge('warn_percent' => '')
    tick
    Setting.plugin_stopwatch = Setting.plugin_stopwatch.merge('warn_percent' => '80')
    @issue.update_columns(estimated_hours: 1.0)
    tick
    assert_empty Catcher.pushes
  end

  test "heads-up shortly before the maximum timer length stops it" do
    start(ago: (10.hours - 10.minutes))
    tick
    tick
    assert_equal ['stopwatch-heads-up'], tags.uniq & ['stopwatch-heads-up']
    assert_equal 1, tags.count('stopwatch-heads-up')
    assert_match(/stops by itself at \d\d:\d\d/, Catcher.pushes.find { |p| p[:tag] == 'stopwatch-heads-up' }[:body])
  end

  test "stopping by itself at the limit says so" do
    Setting.plugin_stopwatch = Setting.plugin_stopwatch.merge('warn_percent' => '')
    start(ago: 11.hours)
    tick
    refute timer.running?
    assert_equal ['stopwatch-stopped'], tags
    assert_match(/stopped at the 10 hour limit/, Catcher.pushes.first[:body])
  end

  test "overtime timer still running after the reminder time" do
    Setting.plugin_stopwatch = Setting.plugin_stopwatch.merge('warn_percent' => '', 'stop_time' => '00:00',
                                                              'max_timer_hours' => '')
    start(ago: 3.hours) # started after closing (midnight): overtime
    assert_nil timer.closes_at
    tick
    tick
    assert_equal ['stopwatch-overtime'], tags
    assert_match(/has run 2 hours/, Catcher.pushes.first[:body])
  end

  test "no overtime reminder without a closing time" do
    Setting.plugin_stopwatch = Setting.plugin_stopwatch.merge('warn_percent' => '', 'max_timer_hours' => '')
    start(ago: 3.hours)
    tick
    assert_empty Catcher.pushes
  end

  test "a manager stopping the timer tells its owner" do
    start(ago: 1.hour)
    manager = User.find(1)
    timer.stop_for(by: manager)
    assert_equal ['stopwatch-stopped'], tags
    assert_equal "#{manager.name} stopped your timer on ##{@issue.id} #{@issue.subject}.", Catcher.pushes.first[:body]
  end

  test "stopping your own timer sends nothing" do
    start(ago: 1.hour)
    timer.stop
    timer.stop_for(by: @user)
    assert_empty Catcher.pushes
  end

  test "the timer's JSON says how much of the estimate is used, for the phone timer bar" do
    start(ago: 70.minutes)
    json = JSON.parse(timer.to_json)
    assert_equal({ 'percent' => 83, 'state' => 'low' }, json['budget'])
    Setting.plugin_stopwatch = Setting.plugin_stopwatch.merge('warn_percent' => '')
    assert_nil JSON.parse(timer.to_json)['budget']
  end

  test "the tick job checks for notices" do
    start(ago: 70.minutes)
    StopwatchTimerTickJob.perform_now(@user.id, timer.tick_token)
    assert_equal ["stopwatch-budget-#{@issue.id}"], tags
  end

  test "pushes say how long they may take to arrive before they're dropped" do
    start(ago: 70.minutes)
    tick
    timer.stop_for(by: User.find(1))
    assert_equal [30.minutes.to_i, 2.hours.to_i], Catcher.pushes.map { |p| p[:ttl] }
  end

  test "upcoming notices: when each one is due" do
    travel_to Time.now.change(usec: 0) do
      start(ago: 30.minutes) # 0.5 + 0.5 of 2 hours: 80% at 1.6 h, over at 2 h
      upcoming = Stopwatch::Notices.upcoming(timer)
      assert_in_delta 36.minutes.from_now, upcoming["low-#{@issue.id}"], 2
      assert_in_delta 60.minutes.from_now, upcoming["over-#{@issue.id}"], 2
      assert_in_delta 9.5.hours.from_now - 15.minutes, upcoming['heads_up'], 2
      assert_in_delta 9.5.hours.from_now, upcoming['stop'], 2
    end
  end

  test "a notice due before the next check is scheduled for its second" do
    start(ago: 65.minutes + 30.seconds) # 0.5 h saved + 1.09 h: 80% (1.6 h) is 30 seconds away
    clear_enqueued_jobs
    StopwatchNoticeJob.schedule_upcoming(timer)
    jobs = enqueued_jobs.select { |j| j['job_class'] == 'StopwatchNoticeJob' }
    assert_equal 1, jobs.size
    assert_in_delta 31.seconds.from_now.to_f, jobs.first['scheduled_at'].then { |t| t.is_a?(String) ? Time.parse(t).to_f : t.to_f }, 3
  end

  test "the scheduled job sends the notice on time, once" do
    start(ago: 66.minutes + 1.second)
    StopwatchNoticeJob.perform_now(@user.id, timer.tick_token)
    StopwatchNoticeJob.perform_now(@user.id, timer.tick_token)
    assert_equal ["stopwatch-budget-#{@issue.id}"], tags
  end

  test "a scheduled job from an earlier run does nothing" do
    start(ago: 66.minutes + 1.second)
    old_token = timer.tick_token
    start(ago: 66.minutes + 1.second)
    Catcher.pushes = []
    StopwatchNoticeJob.perform_now(@user.id, old_token)
    assert_empty Catcher.pushes
  end

  test "the per-minute saves start again when they stopped (e.g. after a restart)" do
    start(ago: 10.minutes)
    t = timer
    t.ensure_ticking
    assert_no_enqueued_jobs(only: StopwatchTimerTickJob) { timer.ensure_ticking }
    data = t.send(:data)
    data[:ticked_at] = 5.minutes.ago.to_i
    t.save
    old_token = timer.tick_token
    assert_enqueued_with(job: StopwatchTimerTickJob) { timer.ensure_ticking }
    assert_not_equal old_token, timer.tick_token, 'a chain still alive stops'
  end

  test "an open page asking for the timer restarts lost saves" do
    start(ago: 10.minutes)
    t = timer
    data = t.send(:data)
    data[:ticked_at] = nil
    t.save
    controller = StopwatchTimersController.new
    User.current = User.find(@user.id)
    controller.send(:find_timer)
    assert Time.at(timer.send(:data)[:ticked_at]) > 1.minute.ago
  ensure
    User.current = nil
  end
end

