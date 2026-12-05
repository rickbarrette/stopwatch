module Stopwatch
  # The staff guide in doc/. redmine_qbo's {{qbo_doc_index}} wiki macro lists it through the :qbo_docs hook, and
  # {{qbo_value(stopwatch.*)}} shows these settings in it. Without redmine_qbo nothing calls these hooks.
  class DocsHookListener < Redmine::Hook::Listener
    def qbo_docs(_context = {})
      { name: 'stopwatch', title: 'Stopwatch', plugin: :stopwatch, position: 180 }
    end

    def qbo_doc_values(_context = {})
      hours = Stopwatch.max_timer_hours
      hour, minute = Stopwatch.stop_time
      { 'stopwatch.start' => start_text,
        'stopwatch.max_hours' => hours ? "#{hours % 1 == 0 ? hours.to_i : hours} hours" : 'no limit',
        'stopwatch.closing_time' => hour ? Time.utc(2000, 1, 1, hour, minute).strftime('%-l:%M %p') : 'none',
        'stopwatch.warn_percent' => (warn = Stopwatch.warn_percent) ? "at #{warn.round}% of the estimate" : 'off',
        'stopwatch.overtime_hours' => (over = Stopwatch.overtime_reminder_hours) ? "#{over % 1 == 0 ? over.to_i : over} hours" : 'never (turned off)' }
    end

    private

    # What Start tracking on an issue does, from the default activity setting
    def start_text
      case (default = Stopwatch.default_activity)
      when nil, 'always_ask' then 'asks for the activity and a comment first'
      when 'system' then "starts right away with the project's default activity"
      else "starts right away as #{default.name}"
      end
    end
  end
end
