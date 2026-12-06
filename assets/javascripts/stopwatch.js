
window.initStopwatch = function(config){
  var currentTimerUrl = config.currentTimerUrl;
  var hourFormat = config.hourFormat;
  var locales = config.locales;

  var hoursRe = hourFormat.replace(/0+/g, '\\d+').replace(/\./g, '\\.');
  var titleRegexp = new RegExp('^(' + hoursRe + ' - )?(.*)$');
  var menuItemRegexp = new RegExp('^(.*?)( \\(' + hoursRe + '\\))?$')

  // The timer as last read from the server, and when (to count up from it between checks)
  var current = null;
  var fetchedAt = 0;
  var pollTimeout = null;
  var tickInterval = null;
  var POLL_MS = 60000;
  var TICK_MS = 15000;

  // Same output as Redmine's format_hours: "1:05" (minutes setting) or "1.08" / "1,08" (decimal)
  var formatHours = function(hours){
    var minutes = Math.round(hours * 60);
    if (hourFormat.indexOf(':') >= 0) {
      var m = minutes % 60;
      return Math.floor(minutes / 60) + ':' + (m < 10 ? '0' : '') + m;
    }
    var sep = hourFormat.replace(/\d/g, '') || '.';
    return (minutes / 60).toFixed(2).replace('.', sep);
  };

  // Hours to show now: what the server said plus the time since, but never past when the timer
  // stops by itself (closing time / maximum length); the next check then shows it stopped
  var hoursNow = function(){
    if (!current || !current.running || typeof current.hours !== 'number') return null;
    var now = Date.now();
    if (current.stops_at) now = Math.min(now, current.stops_at * 1000);
    return current.hours + Math.max(now - fetchedAt, 0) / 3600000;
  };

  var highlightTimer = function(id, timeHtml){
    $('table.time-entries tr.time-entry.running').removeClass('running');
    if(id && id != ''){
      $('table.time-entries tr.time-entry').each(function(idx, el){
        var tr = $(el);
        var trId = tr.attr('id');
        if (trId && trId == 'time-entry-'+id) {
          tr.addClass('running');
          if (timeHtml) {
            tr.find('td.hours').html(timeHtml)
          }
        }
      });
    }
  };

  var updateSpentTime = function(spentTime){
    // update window title
    var s = ''
    if (spentTime){
      s = spentTime + ' - ';
    }
    var match = titleRegexp.exec(document.title);
    document.title = s + match[2];

    // update menu item
    var a = $('a#stopwatch-menu');
    if (a.length) {
      match = menuItemRegexp.exec(a.text());
      a.text(match[1] + (spentTime ? ' (' + spentTime + ')' : ''));
    }
  };

  // The phone timer bar (stopwatch.css shows it on narrow screens only)
  var updateBar = function(spentTime){
    var bar = document.getElementById('stopwatch-bar');
    if (!bar) return;
    var running = !!(current && current.running);
    bar.hidden = !running;
    document.documentElement.classList.toggle('stopwatch-bar-shown', running);
    if (!running) return;

    var what = bar.querySelector('.stopwatch-bar-what');
    var label = locales.running;
    var href = config.timeEntriesUrl;
    if (current.issue) {
      label = '#' + current.issue.id + ' ' + current.issue.subject;
      href = config.issueUrl + current.issue.id;
    } else if (current.project) {
      label = current.project;
    }
    bar.querySelector('.stopwatch-bar-label').textContent = label;
    what.setAttribute('href', href);
    what.setAttribute('title', label);
    bar.querySelector('.stopwatch-bar-time').textContent = spentTime || '';

    // Running out of time on the issue (amber) or over its estimate (red), when that warning is on
    var budget = current.budget;
    var state = budget && budget.state;
    bar.classList.toggle('stopwatch-bar-low', state === 'low');
    bar.classList.toggle('stopwatch-bar-over', state === 'over');
    // Others timing the same job: "+1", their names on a long press / hover
    var others = (budget && budget.others) || [];
    var more = bar.querySelector('.stopwatch-bar-others');
    if (more) {
      more.hidden = !others.length;
      more.textContent = others.length ? '+' + others.length : '';
      more.title = others.length ? locales.others.replace('%{names}', others.join(', ')) : '';
    }
    var badge = bar.querySelector('.stopwatch-bar-budget');
    if (badge) {
      badge.hidden = !state;
      badge.textContent = state ? budget.percent + '%' : '';
      badge.title = state ? locales.budget.replace('%{percent}', budget.percent) : '';
    }
  };

  // Redraws the time shown everywhere from the local count
  var tick = function(){
    var h = hoursNow();
    var spent = h === null ? (current && current.running ? current.time_spent : null) : formatHours(h);
    updateSpentTime(spent);
    updateBar(spent);
  };

  var schedulePoll = function(){
    window.clearTimeout(pollTimeout);
    pollTimeout = null;
    if (current && current.running) {
      pollTimeout = window.setTimeout(refresh, POLL_MS);
    }
  };

  var highlightRunningTimer = function(data){
    current = data || null;
    fetchedAt = Date.now();
    if (current && current.running && current.time_entry_id) {
      highlightTimer(current.time_entry_id, current.html_time_spent);
      if (!tickInterval) tickInterval = window.setInterval(tick, TICK_MS);
    } else {
      current = null;
      highlightTimer();
      window.clearInterval(tickInterval);
      tickInterval = null;
    }
    tick();
    schedulePoll();
  };

  var fetchCurrentTimer = function(successHandler){
    $.ajax(currentTimerUrl, {
      type: 'GET',
      cache: false,
      contentType: 'application/octet-stream', // suppress the ajax-indicator that's bound to ajax events in application.js
      success: successHandler
    });
  };

  // Turns every issue Start/Stop link into Start, except the running issue's, which becomes Stop
  var fixIssueLinks = function(runningIssueId){
    $('a.stopwatch_issue_timer').each(function(){
      var a = $(this);
      var href = a.attr('href');
      if (runningIssueId && a.data('issueId') == runningIssueId) {
        a.attr('href', href.replace(/start$/, 'stop'));
        a.find('span').text(locales.stopTimer);
      } else {
        a.attr('href', href.replace(/stop$/, 'start'));
        a.find('span').text(locales.startTimer);
      }
    });
  };

  // Reads the timer again. A timer stopped elsewhere (another device, closing time, a manager) or
  // started elsewhere updates the page, including the issue Start/Stop links.
  var refresh = function(){
    var before = current && current.running ? current.time_entry_id : null;
    fetchCurrentTimer(function(data){
      var after = data && data.running ? data.time_entry_id : null;
      highlightRunningTimer(data);
      if (before !== after) fixIssueLinks(after && data.issue_id);
    });
  };

  // Phones freeze a page in the background (and the installed app is often just switched back to),
  // so read the timer again whenever the page comes back into view
  document.addEventListener('visibilitychange', function(){
    if (document.visibilityState === 'visible' && document.getElementById('stopwatch-bar')) refresh();
  });
  window.addEventListener('pageshow', function(e){
    if (e.persisted && document.getElementById('stopwatch-bar')) refresh();
  });

  $(document).on('click', '#stopwatch-bar .stopwatch-bar-stop', function(){
    var button = this;
    button.disabled = true;
    $.ajax(config.stopTimerUrl, {
      type: 'POST',
      dataType: 'json',
      headers: { 'X-CSRF-Token': $('meta[name="csrf-token"]').attr('content') },
      success: function(data){
        highlightRunningTimer(data);
        fixIssueLinks(null);
      },
      error: function(){ window.alert(locales.stopFailed); },
      complete: function(){ button.disabled = false; }
    });
  });

  return({
    highlightRunningTimer: highlightRunningTimer,
    refresh: refresh,
    timerStopped: function(){
      highlightRunningTimer();
      // no running timer -> all links will start a timer
      fixIssueLinks(null);
    },
    timerStarted: function(data){
      highlightRunningTimer(data);
      // all links will start a timer, except the one for the current issue, which has to be turned
      // into a stop link
      if(data.running && data.issue_id) {
        fixIssueLinks(data.issue_id);
      }
    },
    updateStartStopLink: function(id, replacement){
      $(id).replaceWith(function(){
        return $(replacement, { html: $(this).html() });
      });
    },
    setProjectId: function(projectId){
      var a = $('a#stopwatch-menu');
      // Users who can't log time have no stopwatch menu link
      if (!a.length) return;
      a.attr('href', a.attr('href').replace(/\/new.*$/, '/new?project_id='+projectId));
    }
  });
};
