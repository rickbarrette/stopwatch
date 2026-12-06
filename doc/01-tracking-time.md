# Tracking time

The stopwatch logs your time while you work, so you don't have to add it up at the end of the day. Only one timer runs at a time: starting another stops the one that was running.

## On an issue

Click **Start tracking** at the top of the issue, next to **Watch**, or right-click the issue in a list. Start tracking {{qbo_value(stopwatch.start)}}. Click **Stop tracking** when you stop working on it.

The time goes on your time entry for that issue today. Starting the same issue again later in the day adds to that entry, rather than making a new one.

## Log time

**Log time** in the account menu (top right, or the ☰ menu on a phone) opens today's time entries:

* **Start** or **Stop** the timer on any entry. Starting one again adds to it.
* **Edit** an entry to fix its hours, activity or comment. **Save and continue** saves it and keeps the list open.
* **New entry** at the bottom logs time on a project or issue. An entry saved with 0 hours starts its timer.

You can also start or stop the timer on an entry by right-clicking it in Spent time.

## Seeing what's running

While a timer runs, its hours and minutes show next to **Log time**, at the front of the browser tab's title, and highlighted in time entry lists. The time is saved every minute, even with Redmine closed, so others see it on the issue as it grows.

An issue's **Spent time** counts up while anyone's timer runs on it, yours or someone else's, without reloading the page. Time on subtasks counts in the total. You need permission to see spent time.

On a phone, a running timer shows as a bar at the bottom of every page: the issue, the time, and **Stop**. Tap the issue to open it. The bar catches up as soon as you come back to Redmine, so a timer started or stopped on another device shows right away.

## Running out of time

Running out of time warning: {{qbo_value(stopwatch.warn_percent)}}. It's for issues estimated over an hour, and counts everyone's time on the issue. When the warning is due, the phone bar turns amber with the percent used, then red once the estimate is passed. With notifications on, you also get one at each point.

When several people are on the same job, everyone's time counts, including timers still running. Each of you gets the warning and is told who else is on it, and the bar shows **+1** (hold it to see who). The person the issue is assigned to is told once when the job is running out of time and again when it goes over, unless they're working on it themselves.
