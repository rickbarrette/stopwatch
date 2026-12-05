require File.expand_path('../../test_helper', __FILE__)

# The staff guide in doc/, for redmine_qbo's {{qbo_doc_index}} (through the :qbo_docs hook)
class StopwatchDocsTest < ActiveSupport::TestCase
  fixtures :enumerations

  def listener
    Stopwatch::DocsHookListener.instance
  end

  def test_the_guide_has_pages_with_titles
    pages = Dir[File.expand_path('../../doc/*.md', __dir__)]
    assert pages.any?
    pages.each { |page| assert_match(/\A# \S/, File.read(page), "#{File.basename(page)} starts with its title") }
  end

  def test_the_guide_shows_the_timer_settings
    with_settings plugin_stopwatch: { 'default_activity' => 'always_ask', 'max_timer_hours' => '8', 'stop_time' => '17:30' } do
      values = listener.qbo_doc_values
      assert_equal 'asks for the activity and a comment first', values['stopwatch.start']
      assert_equal '8 hours', values['stopwatch.max_hours']
      assert_equal '5:30 PM', values['stopwatch.closing_time']
      assert_equal 'off', values['stopwatch.warn_percent']
      assert_equal '2 hours', values['stopwatch.overtime_hours']
    end
    with_settings plugin_stopwatch: { 'default_activity' => 'system', 'max_timer_hours' => '0', 'stop_time' => '',
                                      'warn_percent' => '80', 'overtime_reminder_hours' => '' } do
      values = listener.qbo_doc_values
      assert_equal 'at 80% of the estimate', values['stopwatch.warn_percent']
      assert_equal 'never (turned off)', values['stopwatch.overtime_hours']
      assert_equal "starts right away with the project's default activity", values['stopwatch.start']
      assert_equal 'no limit', values['stopwatch.max_hours']
      assert_equal 'none', values['stopwatch.closing_time']
    end
    activity = TimeEntryActivity.find(9) # Design
    with_settings plugin_stopwatch: { 'default_activity' => activity.id.to_s, 'max_timer_hours' => '7.5' } do
      values = listener.qbo_doc_values
      assert_equal 'starts right away as Design', values['stopwatch.start']
      assert_equal '7.5 hours', values['stopwatch.max_hours']
    end
  end

  def test_redmine_qbo_lists_the_guide
    skip 'redmine_qbo is not installed' unless defined?(RedmineQbo::Docs)

    source = RedmineQbo::Docs.source('stopwatch')
    assert source
    assert_equal File.expand_path('../../doc', __dir__), File.expand_path(source.path)
  end
end
