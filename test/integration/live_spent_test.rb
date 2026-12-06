require File.expand_path('../test_helper', __dir__)

# The issue page's Spent time counting up while timers run on the issue
class LiveSpentTest < Redmine::IntegrationTest
  fixtures :projects, :users, :email_addresses, :user_preferences, :roles, :members, :member_roles,
           :trackers, :projects_trackers, :enabled_modules, :issue_statuses, :issues,
           :enumerations, :time_entries

  setup do
    @old_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :test
    @issue = Issue.find 1
    @jsmith = User.find_by_login 'jsmith'
    @dlopper = User.find_by_login 'dlopper'
    Role.find(2).add_permission! :view_time_entries
  end

  teardown do
    ActiveJob::Base.queue_adapter = @old_adapter
  end

  def start_timer(user, issue, ago: 30.minutes)
    entry = TimeEntry.create!(project: issue.project, issue: issue, user: user, author: user,
                              spent_on: Date.today, hours: 0.0001, activity: TimeEntryActivity.first)
    timer = Stopwatch::Timer.new(user)
    timer.start entry
    data = timer.send(:data)
    data[:started_at] = data[:session_started_at] = ago.ago.to_i
    timer.save
    entry
  end

  def live
    get "/issues/#{@issue.id}/timer/spent"
    assert_response :success
    JSON.parse(response.body)
  end

  test "spent time includes everyone's running timers on the issue" do
    saved = @issue.spent_hours.to_f
    start_timer @jsmith, @issue
    start_timer @dlopper, @issue, ago: 1.hour
    log_user 'jsmith', 'jsmith'
    json = live
    assert_in_delta saved + 1.5, json['spent'], 0.01
    assert_equal 2, json['spent_rate']
    assert_equal 2, json['total_rate']
    assert_select Nokogiri::HTML(json['html']), 'div.spent-time.attribute div.value'
  end

  test "timers on other issues don't count" do
    start_timer @dlopper, Issue.find(2)
    log_user 'jsmith', 'jsmith'
    json = live
    assert_equal 0, json['total_rate']
    assert_in_delta @issue.spent_hours.to_f, json['spent'], 0.001
  end

  test "a subtask's timer counts in the total, not the issue's own" do
    child = Issue.generate!(project: @issue.project, parent_issue_id: @issue.id)
    start_timer @dlopper, child
    log_user 'jsmith', 'jsmith'
    json = live
    assert_equal 0, json['spent_rate']
    assert_equal 1, json['total_rate']
    assert_in_delta json['spent'] + 0.5, json['total'], 0.01
  end

  test "needs permission to see time" do
    Role.find(1).remove_permission! :view_time_entries
    Role.find(2).remove_permission! :view_time_entries
    log_user 'jsmith', 'jsmith'
    get "/issues/#{@issue.id}/timer/spent"
    assert_response :forbidden
  end

  test "an issue the user can't see is not found" do
    log_user 'jsmith', 'jsmith'
    get '/issues/999999/timer/spent'
    assert_response :not_found
  end

  test "the issue page carries the live state" do
    start_timer @dlopper, @issue
    log_user 'jsmith', 'jsmith'
    get "/issues/#{@issue.id}"
    assert_response :success
    assert_select 'div#stopwatch-live-spent[hidden][data-url=?]', "/issues/#{@issue.id}/timer/spent"
    state = JSON.parse(css_select('div#stopwatch-live-spent').first['data-state'])
    assert_equal 1, state['spent_rate']
  end

  test "no live state without permission to see time" do
    Role.find(1).remove_permission! :view_time_entries
    log_user 'jsmith', 'jsmith'
    get "/issues/#{@issue.id}"
    assert_response :success
    assert_select 'div#stopwatch-live-spent', 0
  end
end
