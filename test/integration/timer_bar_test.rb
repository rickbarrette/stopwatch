require File.expand_path('../test_helper', __dir__)

# The phone timer bar and what it reads: the timer's JSON and stopping your own timer
class TimerBarTest < Redmine::IntegrationTest
  fixtures :projects, :users, :email_addresses, :user_preferences, :roles, :members, :member_roles,
           :trackers, :projects_trackers, :enabled_modules, :issue_statuses, :issues,
           :enumerations, :time_entries

  setup do
    @old_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :test
    @issue = Issue.find 1
    @user = User.find_by_login 'jsmith'
    @entry = TimeEntry.create!(project: @issue.project, issue: @issue, user: @user, author: @user,
                               spent_on: Date.today, hours: 1, activity: TimeEntryActivity.first)
  end

  teardown do
    ActiveJob::Base.queue_adapter = @old_adapter
  end

  def start_timer(ago: 30.minutes)
    timer = Stopwatch::Timer.new(@user)
    timer.start @entry
    data = timer.send(:data)
    data[:started_at] = data[:session_started_at] = ago.ago.to_i
    timer.save
  end

  def timer
    Stopwatch::Timer.new(User.find(@user.id))
  end

  test "signed-in pages carry the bar, hidden until the script fills it in" do
    log_user 'jsmith', 'jsmith'
    get '/projects/ecookbook'
    assert_response :success
    assert_select 'div#stopwatch-bar[hidden] button.stopwatch-bar-stop'
  end

  test "anonymous pages have no bar" do
    get '/projects/ecookbook'
    assert_response :success
    assert_select 'div#stopwatch-bar', 0
  end

  test "current timer says what is timed, how long and when it stops by itself" do
    start_timer
    log_user 'jsmith', 'jsmith'
    get '/stopwatch_timers/current'
    assert_response :success
    json = JSON.parse(response.body)
    assert json['running']
    assert_equal @entry.id, json['time_entry_id']
    assert_equal({ 'id' => @issue.id, 'subject' => @issue.subject }, json['issue'])
    assert_equal @issue.project.name, json['project']
    assert_in_delta 1.5, json['hours'], 0.05
    # default maximum timer length of 10 hours, 30 minutes in
    assert_in_delta 9.5.hours.from_now.to_i, json['stops_at'], 120
  end

  test "stop_current stops your own timer and answers with it stopped" do
    start_timer
    log_user 'jsmith', 'jsmith'
    post '/stopwatch_timers/stop_current'
    assert_response :success
    json = JSON.parse(response.body)
    refute json['running']
    assert_nil json['stops_at']
    refute timer.running?
    assert_in_delta 1.5, @entry.reload.hours, 0.05
  end

  test "stop_current with no timer running is fine" do
    log_user 'jsmith', 'jsmith'
    post '/stopwatch_timers/stop_current'
    assert_response :success
    refute JSON.parse(response.body)['running']
  end

  test "stop_current needs a signed-in user" do
    post '/stopwatch_timers/stop_current'
    assert_response 302
  end
end
