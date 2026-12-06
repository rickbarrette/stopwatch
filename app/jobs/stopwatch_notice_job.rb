# Sends a timer's push notice on the second it's due (running out of time, the heads-up before an automatic
# stop, the stop itself, an overtime reminder), instead of at the next once-a-minute save. Scheduled by
# StopwatchTimerTickJob for notices due before its next run; does nothing if the timer was stopped or restarted
# meanwhile, and a notice already sent isn't sent again (Timer#mark_notices).
class StopwatchNoticeJob < ActiveJob::Base
  queue_as :default

  # Schedules a job for each notice due before the next tick (within), if the job backend supports delays
  def self.schedule_upcoming(timer, within: StopwatchTimerTickJob::INTERVAL)
    token = timer.tick_token
    horizon = Time.now + within + 5.seconds
    times = Stopwatch::Notices.upcoming(timer).values.select { |t| t <= horizon }.uniq.sort
    # A second late, so the time has really been reached when it runs
    times.each { |t| set(wait_until: t + 1.second).perform_later(timer.user.id, token) }
  rescue NotImplementedError
    nil
  end

  def perform(user_id, token)
    user = User.find_by(id: user_id)
    return unless user

    timer = Stopwatch::Timer.new(user)
    return unless timer.running? && timer.tick_token == token

    timer.update
    Stopwatch::Notices.check(timer)
  rescue StandardError => e
    Rails.logger.error "[Stopwatch] Timer notice failed for user ##{user_id}: #{e.class}: #{e.message}"
  end
end
