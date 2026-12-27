// 기본 캘린더 하나를 읽습니다. 이 프로젝트는 다른 사람과 공유하지 마세요.
// MASC 토큰은 프로젝트 설정의 스크립트 속성 MASC_WEBHOOK_TOKEN에 넣습니다.
const CALENDAR_EVENTS = 'https://www.googleapis.com/calendar/v3/calendars/primary/events';
const CALENDAR_POSITION = 'masc_calendar_position';
const CHECK_MINUTES = 5;
// 한 페이지에서 전송을 다시 시도해야 할 때 같은 일정을 많이 보내지 않도록 나눕니다.
const EVENTS_PER_PAGE = 25;
const TIME_FIELDS = '(date,dateTime,timeZone)';
const READ_FIELDS = 'kind,nextPageToken,nextSyncToken,items(id,status,updated,htmlLink,' +
  'recurringEventId,originalStartTime' + TIME_FIELDS + ',start' + TIME_FIELDS + ',end' + TIME_FIELDS + ')';

function installCalendarEvents() {
  syncCalendar_(true);
}

function checkCalendarEvents() {
  syncCalendar_(false);
}

function hasText_(value) {
  return typeof value === 'string' && value.trim().length > 0;
}

function newPosition_(account, syncToken) {
  return { account: account, destination: MASC_URL, syncToken: syncToken,
    pageToken: null, batch: Utilities.getUuid(), received: [] };
}

function readPosition_(store, account) {
  const raw = store.getProperty(CALENDAR_POSITION);
  if (raw === null) {
    const first = newPosition_(account, null);
    store.setProperty(CALENDAR_POSITION, JSON.stringify(first));
    return first;
  }
  const position = JSON.parse(raw);
  if (!position || position.account !== account || position.destination !== MASC_URL) {
    throw new Error('계정이나 수신 주소가 달라졌습니다. 별도 프로젝트에 연결하세요.');
  }
  if (!hasText_(position.batch) || !Array.isArray(position.received) || !position.received.every(hasText_)
      || !(position.syncToken === null || hasText_(position.syncToken))
      || !(position.pageToken === null || hasText_(position.pageToken))) {
    throw new Error('저장한 캘린더 조회 위치를 확인할 수 없습니다.');
  }
  return position;
}

function fetchCalendar_(position) {
  const query = ['showDeleted=true', 'maxResults=' + EVENTS_PER_PAGE,
    'fields=' + encodeURIComponent(READ_FIELDS)];
  if (position.syncToken) query.push('syncToken=' + encodeURIComponent(position.syncToken));
  if (position.pageToken) query.push('pageToken=' + encodeURIComponent(position.pageToken));
  const response = request_('Google Calendar', CALENDAR_EVENTS + '?' + query.join('&'), {
    method: 'get', headers: { Authorization: 'Bearer ' + ScriptApp.getOAuthToken() },
  });
  const status = response.getResponseCode();
  if (status === 410 && position.syncToken) return null;
  if (status !== 200) throw new Error('Google Calendar 조회 실패 (HTTP ' + status + ')');
  const page = json_('Google Calendar', response);
  if (!page || page.kind !== 'calendar#events' || (page.items !== undefined && !Array.isArray(page.items))
      || (page.nextPageToken !== undefined && !hasText_(page.nextPageToken))
      || (page.nextSyncToken !== undefined && !hasText_(page.nextSyncToken))
      || (page.nextPageToken === undefined) === (page.nextSyncToken === undefined)
      || (page.nextPageToken && page.nextPageToken === position.pageToken)) {
    throw new Error('Google Calendar의 다음 조회 위치를 확인할 수 없습니다.');
  }
  return page;
}

function request_(name, url, options) {
  try {
    return UrlFetchApp.fetch(url, Object.assign({}, options, {
      muteHttpExceptions: true, followRedirects: false,
    }));
  } catch (error) {
    throw new Error(name + ' 연결에 실패했습니다. 다음 실행에서 다시 읽습니다.');
  }
}

function json_(name, response) {
  try {
    return JSON.parse(response.getContentText());
  } catch (error) {
    throw new Error(name + ' 응답을 읽을 수 없습니다.');
  }
}

// MASC Webhook_protocol.named_event_id의 전송 ID 규칙입니다. 이벤트 키는 비워 두세요.
function receiptId_(deliveryId) {
  const name = ['lane-webhook-named-v1', MASC_INSTALLATION, MASC_BINDING, deliveryId];
  const bytes = Utilities.computeDigest(Utilities.DigestAlgorithm.SHA_256,
    JSON.stringify(name), Utilities.Charset.UTF_8);
  return 'webhook:' + Array.from(bytes, function (b) { return (b & 255).toString(16).padStart(2, '0'); }).join('');
}

function change_(position, kind, detail) {
  const body = { account: position.account, kind: kind, detail: detail };
  // 결과가 오지 않아 같은 페이지를 다시 보내도 같은 ID와 본문을 사용합니다.
  const digest = Utilities.computeDigest(Utilities.DigestAlgorithm.SHA_256,
    JSON.stringify(body), Utilities.Charset.UTF_8);
  body.id = 'gcal:' + position.batch + ':' + Utilities.base64EncodeWebSafe(digest);
  return { body: body, receiptId: receiptId_(body.id) };
}

function sendChange_(token, change) {
  const response = request_('MASC', MASC_URL, mascPost_(token, change.body));
  const status = response.getResponseCode();
  if (status !== 202) throw new Error('MASC가 변경을 받지 못했습니다 (HTTP ' + status + ')');
  const receipt = json_('MASC', response);
  if (!receipt || receipt.event_id !== change.receiptId
      || (receipt.state !== 'retained' && receipt.state !== 'already_retained')) {
    throw new Error('MASC의 수신 기록을 확인할 수 없습니다.');
  }
}

function deliverPage_(store, token, position, events) {
  const changes = events.map(function (event) {
    return change_(position, 'calendar_event_changed', eventDetail_(position.account, event));
  });
  // 같은 페이지의 순서가 달라져도 수신을 확인한 변경만 건너뜁니다.
  const current = new Set(changes.map(function (change) { return change.receiptId; }));
  position.received = position.received.filter(function (id) { return current.has(id); });
  for (const change of changes) {
    if (position.received.indexOf(change.receiptId) >= 0) continue;
    sendChange_(token, change);
    position.received.push(change.receiptId);
    store.setProperty(CALENDAR_POSITION, JSON.stringify(position));
  }
}

function calendarTime_(time) {
  if (!time) return undefined;
  return { date: time.date, dateTime: time.dateTime, timeZone: time.timeZone };
}

function eventDetail_(account, event) {
  if (!event || !hasText_(event.id)) throw new Error('ID가 없는 일정입니다.');
  return {
    calendar_id: account, event_id: event.id, status: event.status,
    updated: event.updated, event_url: event.htmlLink,
    start: calendarTime_(event.start), end: calendarTime_(event.end),
    recurring_event_id: event.recurringEventId, original_start: calendarTime_(event.originalStartTime),
  };
}

function syncCalendar_(install) {
  const lock = LockService.getUserLock();
  if (!lock.tryLock(0)) {
    if (install) throw new Error('이미 조회 중입니다. 조회가 끝나면 설치하세요.');
    return;
  }
  try {
    const account = Session.getEffectiveUser().getEmail();
    const token = PropertiesService.getScriptProperties().getProperty('MASC_WEBHOOK_TOKEN');
    if (!hasText_(account)) throw new Error('캘린더를 읽을 계정을 확인하세요.');
    if (!hasText_(token)) throw new Error('스크립트 속성에 MASC_WEBHOOK_TOKEN을 넣으세요.');
    if (!MASC_URL.startsWith('https://')) throw new Error('외부에서 열리는 HTTPS 수신 주소를 사용하세요.');
    const store = PropertiesService.getUserProperties();
    let position = readPosition_(store, account);
    for (;;) {
      const page = fetchCalendar_(position);
      if (page === null) {
        // 이전 토큰으로 알 수 없는 변경을 기존 일정의 새 알림으로 대신하지 않습니다.
        sendChange_(token, change_(position, 'calendar_sync_reset', { calendar_id: account }));
        position = newPosition_(account, null);
        store.setProperty(CALENDAR_POSITION, JSON.stringify(position));
        continue;
      }
      if (position.syncToken) deliverPage_(store, token, position, page.items || []);
      if (page.nextPageToken) {
        position.received = [];
        position.pageToken = page.nextPageToken;
        store.setProperty(CALENDAR_POSITION, JSON.stringify(position));
      } else {
        store.setProperty(CALENDAR_POSITION, JSON.stringify(newPosition_(account, page.nextSyncToken)));
        break;
      }
    }
    if (install) {
      const handler = 'checkCalendarEvents';
      const exists = ScriptApp.getProjectTriggers().some(function (t) {
        return t.getHandlerFunction() === handler && t.getEventType() === ScriptApp.EventType.CLOCK;
      });
      if (!exists) ScriptApp.newTrigger(handler).timeBased().everyMinutes(CHECK_MINUTES).create();
    }
  } finally {
    lock.releaseLock();
  }
}
