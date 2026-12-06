# The issue page's Spent time, live (stopwatch.js asks every minute while a timer runs on the issue). Answers the
# hours and Redmine's own markup for the Spent time row, with the running timers' time included.
class StopwatchIssueSpentController < StopwatchController
  helper :issues

  def show
    issue = Issue.visible.find_by(id: params[:issue_id])
    return render_404 unless issue
    return deny_access unless User.current.allowed_to?(:view_time_entries, issue.project)

    live = Stopwatch::LiveSpent.new(issue)
    render json: live.as_json.merge(html: live.total.positive? ? row_html(issue, live) : nil)
  end

  private

  # The Spent time row as Redmine draws it (IssuesHelper), with the live hours
  def row_html(issue, live)
    issue.define_singleton_method(:spent_hours) { live.spent }
    issue.define_singleton_method(:total_spent_hours) { live.total }
    view = view_context
    view.content_tag('div', view.content_tag('div', "#{l(:label_spent_time)}:", class: 'label') +
                            view.content_tag('div', view.issue_spent_hours_details(issue), class: 'value'),
                     class: 'spent-time attribute')
  end
end
