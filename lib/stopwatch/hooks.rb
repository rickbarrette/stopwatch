module Stopwatch
  class Hooks < Redmine::Hook::ViewListener
    render_on :view_layouts_base_html_head,
      partial: 'stopwatch/hooks/layouts_base_html_head'
    render_on :view_layouts_base_body_bottom,
      partial: 'stopwatch/hooks/layouts_base_body_bottom'
    # The issue page: Spent time counts up while a timer runs on the issue (stopwatch.js)
    def view_issues_show_details_bottom(context = {})
      issue = context[:issue]
      return '' unless issue && User.current.logged? && User.current.allowed_to?(:view_time_entries, issue.project)

      live = Stopwatch::LiveSpent.new(issue)
      context[:hook_caller].tag.div(id: 'stopwatch-live-spent', hidden: true,
                                    data: { url: context[:hook_caller].issue_live_spent_path(issue),
                                            state: live.as_json.to_json })
    end

    render_on :view_time_entries_context_menu_start,
      partial: 'stopwatch/hooks/time_entries_context_menu_start'

    # This hook is natively provided by Redmine 7's issues context menu view
    def view_issues_context_menu_start(context = {})
      issues = context[:issues]
      
      # We only append our element if exactly one issue is highlighted
      return '' unless issues&.one?

      issue = issues.first
      return '' unless User.current.allowed_to?(:log_time, issue.project)

      # hook_caller is the view rendering the context menu
      view = context[:hook_caller]
      timer = Stopwatch::IssueTimer.new(issue: issue)

      link = if timer.running?
               IssueLinks.new(issue, view).stop_timer
             else
               IssueLinks.new(issue, view).start_timer
             end

      view.content_tag(:li, link)
    end
  end
end
