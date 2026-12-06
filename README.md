# Stopwatch Plugin for Redmine [![Test with Redmine](https://github.com/jkraemer/stopwatch/actions/workflows/redmine.yml/badge.svg)](https://github.com/jkraemer/stopwatch/actions/workflows/redmine.yml)

Minimal plugin that aims to make tracking your time with Redmine much easier.

## Features

- Adds a **Log time** menu item to the account menu (top right)
- That link leads to an overlay listing today's time entries, with a form that
  allows editing existing or creating a new entry.
- Time entries can be started / stopped from the overlay as well as via their
  context menu. There can only be one currently running entry, which will be
  periodically updated with the time lapsed since it was started. Previously
  running entry is stopped automatically when another is started.
- The hours:minutes of the currently *running* entry is highlighted in time
  entry listings as well as shown next to the **Log time** menu item as well as
  in the window title.
- Creating an entry with 0 minutes saves it in *running* state.

![Screenshot](https://github.com/jkraemer/stopwatch/raw/screenshots/img/screenshot.png)

## Changes in this fork

This is a fork of [jkraemer/stopwatch](https://github.com/jkraemer/stopwatch), modified by
Rick Barrette (2026):

- **Redmine 7:** requires Redmine 7.0+. The issue context-menu Start/Stop entry now uses Redmine 7's
  `view_issues_context_menu_start` hook instead of patching `ContextMenusController` (July 2026).
- **Colour-coded Start/Stop:** an optional setting ("Color-code Start/Stop") shows the issue Start
  link in green and Stop in red, with tinted buttons on mobile (March 2026; colours adjusted for
  readable contrast in October 2026).
- **Timer safety (October 2026):**
  - *Maximum timer length* setting (default 10 hours): a forgotten timer is stopped at the limit and
    its time entry's comment is flagged, instead of adding a night or weekend of hours.
  - *Closing time* setting (e.g. 17:00, in each user's time zone): a timer started before closing
    stops at closing time, so no time is logged after it, and the entry's comment says so. A timer
    started after closing is overtime and keeps running, up to the maximum timer length. Blank for none.
  - Running timers are saved every minute on the server (a background job), so issues show the time
    live even with no browser open; open tabs keep saving too. If Redmine restarted and those saves
    were lost, the next open tab starts them again. Saves lock the timer, so several tabs
    can't add the same time twice.
  - Closing an issue stops any timer running on it first, so the logged time is final (e.g. before
    billing). Deleting a time entry only stops the timer if it runs on that entry.
  - Issue timers require an issue the user can see; starting twice moves the timer instead of
    erroring.
  - Tests run against Redmine 7.0.
- **Running timers page (October 2026):** a top-menu page listing everyone's running timers, with
  owner, issue, project, activity, start time, how long it has run and the entry total, oldest first.
  Two role permissions: *View running timers* and *Stop other users' timers*, applied per project.
  A forgotten timer can be stopped at the time the person actually left; hours logged after that
  are taken off the entry, and the entry's comment notes who stopped it.
- **Phone timer bar (December 2026):** on phones (and Redmine installed as a phone app, e.g. with
  redmine_pwa) a running timer shows as a bar at the bottom left: the issue, the time counting up, and a
  Stop button. Phones hide the account menu and window title, where the time shows on wider screens. The
  time is read again whenever the page comes back into view, so a timer stopped or started on another
  device (or stopped at closing time) shows straight away. `GET /stopwatch_timers/current` now also gives
  `hours`, `stops_at`, `issue` and `project`; `POST /stopwatch_timers/stop_current` stops your own timer.
- **Push notifications (December 2026):** with [redmine_pwa](https://github.com/rickbarrette/redmine_pwa)
  installed and notifications turned on, timer owners are told 15 minutes before closing time or the
  maximum length stops their timer, when it has stopped, when someone stops it from Running timers, and
  when an overtime timer (started after closing) is still running after the *Overtime reminder* (default
  2 hours). Each goes on the second it's due (scheduled ahead, with the once-a-minute check as a backup),
  and is dropped rather than shown late if the phone can't get it in time. Sent through redmine_pwa's `:pwa_push` hook only: without it nothing happens, and stopwatch
  doesn't depend on it.
- **Running out of time warning (December 2026):** an optional setting (percent of the estimate, blank
  for off). For issues estimated over an hour, once that much of the estimate is used (everyone's time on
  the issue), the phone timer bar turns amber with the percent, then red past the estimate, and a push
  goes at each point. With several people on a job, everyone's running time counts (so the warning comes
  on time when two people use it up twice as fast), each of them is warned once and told who else is on
  it, and the bar shows "+1". The issue's assignee (each member, for a group) is told once per job when
  it's running out of time and when it goes over, unless they're timing it themselves; raising the
  estimate warns them again.
- **Live spent time (December 2026):** an issue's Spent time counts up on the page while anyone's
  timer runs on it (subtasks' timers count in the total), and the row appears if the issue had no time
  yet. The page counts locally, checks every minute while a timer runs (every few minutes otherwise and on
  coming back into view), and shows Redmine's own Spent time markup. Needs *View spent time*.

## Installation

Add the plugin to your Redmine installation's `plugins` folder, run `bundle
install` and restart Redmine. No database migrations necessary.


## Staff guide

The pages in `doc/` are shown in the wiki's staff guide when [redmine_qbo](https://github.com/rickbarrette/redmine_qbo) (2026.12.1 or later) is installed: they register through its `:qbo_docs` hook, with the timer settings they mention through `:qbo_doc_values`. Without redmine_qbo, nothing changes.

## License

Copyright (C) 2020 [Jens Krämer](https://jkraemer.net)

The Stopwatch plugin for Redmine is free software: you can redistribute
it and/or modify it under the terms of the GNU General Public License as
published by the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

The Stopwatch plugin for Redmine is distributed in the hope that it
will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General
Public License for more details.

You should have received a copy of the GNU General Public License along with
the plugin. If not, see [www.gnu.org/licenses](https://www.gnu.org/licenses/).

