# Forgotten timers

A timer left running would log a night or a weekend of hours. The stopwatch stops it for you:

* **Longest a timer runs:** {{qbo_value(stopwatch.max_hours)}}. A timer that reaches the limit stops there, and the entry's comment says *Timer stopped automatically at the … hour limit - please check these hours*. Fix the hours if you stopped working earlier.
* **Closing time:** {{qbo_value(stopwatch.closing_time)}}. A timer started before closing stops at closing time, and the entry's comment says so. A timer started after closing counts as overtime and keeps running, up to the longest a timer runs.
* **Closing an issue** stops any timer running on it, whoever's it is, so the time on the issue is final when it's closed.

## Notifications

With notifications turned on (see [Notifications](doc:pwa/notifications)), the stopwatch also tells you:

* 15 minutes before closing time or the time limit stops your timer, and when it has stopped;
* when someone stops your timer from **Running timers**;
* when an overtime timer (started after closing) is still running after {{qbo_value(stopwatch.overtime_hours)}}.

## Running timers

People with permission to see running timers have **Running timers** in the top menu. It lists everyone's running timer, oldest first: who, the issue and project, the activity, when it started, how long it has run and the entry's total. **Refresh** updates it.

People who may also stop other people's timers can **Stop** a forgotten one. To stop it at the time the person actually left, fill in **Stopped at** first: the hours logged after that are taken off the entry. Left blank, it stops now. Either way, the entry's comment notes who stopped it and when.
