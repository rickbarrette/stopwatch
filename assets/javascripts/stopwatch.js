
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

  // When the server last answered 401 (signed out), or 0. The page then stops asking by itself: a proxy that counts
  // 401s (fail2ban) would shut out the whole address. Coming back to the page asks again, at most every 5 minutes,
  // in case they signed in in another tab.
  var signedOutAt = 0;
  var SIGNED_OUT_WAIT = 300000;
  var mayAsk = function(){ return !signedOutAt || Date.now() - signedOutAt >= SIGNED_OUT_WAIT; };
  var noteAnswer = function(xhr){ signedOutAt = xhr.status === 401 ? Date.now() : 0; };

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
    if (!mayAsk()) return;
    $.ajax(currentTimerUrl, {
      type: 'GET',
      cache: false,
      contentType: 'application/octet-stream', // suppress the ajax-indicator that's bound to ajax events in application.js
      success: successHandler,
      complete: noteAnswer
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

  // The issue page's Spent time, live: counts up while timers run on the issue (anyone's), from what the server
  // says (every minute while a timer runs, every few minutes otherwise, and when the page comes back into view)
  var liveSpent = (function(){
    var holder = document.getElementById('stopwatch-live-spent');
    if (!holder) return null;
    var url = holder.getAttribute('data-url');
    var st = JSON.parse(holder.getAttribute('data-state') || '{}');
    var at = Date.now();
    var html = null;
    var poll = null;

    var escape = function(s){ return s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'); };
    // Replaces the hours "from" (a whole number, not part of a longer one) at or after position start
    var replaceHours = function(str, from, to, start){
      var re = new RegExp('(?<![\\d.,:])' + escape(from) + '(?!\\d)', 'g');
      re.lastIndex = start;
      var m = re.exec(str);
      if (!m) return { str: str, pos: start };
      return { str: str.slice(0, m.index) + to + str.slice(m.index + from.length), pos: m.index + to.length };
    };

    var draw = function(){
      if (!html) return;
      var h = Math.max(Date.now() - at, 0) / 3600000;
      var spent = st.spent + st.spent_rate * h;
      var total = st.total + st.total_rate * h;
      // Redmine shows one figure, or the issue's own and the total with subtasks
      var r = { str: html, pos: 0 };
      if (st.spent > 0) r = replaceHours(r.str, formatHours(st.spent), formatHours(spent), 0);
      if (st.total !== st.spent) r = replaceHours(r.str, formatHours(st.total), formatHours(total), r.pos);
      var row = document.querySelector('div.issue .attributes .spent-time');
      if (row) {
        row.outerHTML = r.str;
      } else {
        // No time on the issue when the page was drawn, so no Spent time row yet
        var column = document.querySelector('div.issue .attributes .splitcontentright');
        if (column) column.insertAdjacentHTML('beforeend', r.str);
      }
    };

    var refresh = function(){
      window.clearTimeout(poll);
      if (!mayAsk()) return;
      $.ajax(url, {
        type: 'GET',
        cache: false,
        contentType: 'application/octet-stream', // no ajax indicator
        success: function(data){
          st = data;
          at = Date.now();
          html = data.html;
          draw();
        },
        complete: function(xhr){
          noteAnswer(xhr);
          if (!signedOutAt && document.visibilityState === 'visible') poll = window.setTimeout(refresh, st.total_rate > 0 ? POLL_MS : 3 * POLL_MS);
        }
      });
    };

    window.setInterval(function(){ if (st.total_rate > 0) draw(); }, TICK_MS);
    document.addEventListener('visibilitychange', function(){
      if (document.visibilityState === 'visible') refresh();
    });
    if (st.total_rate > 0) refresh(); else poll = window.setTimeout(refresh, 3 * POLL_MS);
    return { refresh: refresh };
  })();

  // A timer started or stopped from this page: show its effect on Spent time at once
  var spentChanged = function(){
    if (liveSpent) window.setTimeout(liveSpent.refresh, 300);
  };

  return({
    highlightRunningTimer: highlightRunningTimer,
    refresh: refresh,
    timerStopped: function(){
      highlightRunningTimer();
      spentChanged();
      // no running timer -> all links will start a timer
      fixIssueLinks(null);
    },
    timerStarted: function(data){
      highlightRunningTimer(data);
      spentChanged();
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
