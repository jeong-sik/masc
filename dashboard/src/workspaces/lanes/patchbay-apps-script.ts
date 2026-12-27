/**
 * The Apps Script a Google account runs to tell a masc Bearer webhook that
 * its calendar changed or new mail arrived. Each account pastes the same
 * code into its own script project: Apps Script runs as that account, so no
 * Cloud app or OAuth client is needed, and `account` says which one sent it.
 */

const TOKEN_PLACEHOLDER = '<저장한-토큰>'

// Bearer ingress considers an Idempotency-Key before a proxy's request ID
// and the body ID. Keep the delivery identity the same on every attempt.
export const appsScriptPostOptions = `function mascPost_(token, body) {
  return {
    method: 'post',
    contentType: 'application/json',
    headers: { Authorization: 'Bearer ' + token, 'Idempotency-Key': body.id },
    payload: JSON.stringify(body),
  };
}`

/** Where a pasted Google script sends to. Every one of them starts with these lines. */
export function mascDestinationLines(url: string, token?: string): readonly string[] {
  return [
    '// MASC로 보낼 주소와 토큰입니다. 토큰은 비밀번호처럼 다루세요.',
    `const MASC_URL = ${JSON.stringify(url)};`,
    `const MASC_TOKEN = ${JSON.stringify(token !== undefined && token !== '' ? token : TOKEN_PLACEHOLDER)};`,
    '',
    appsScriptPostOptions,
  ]
}

// The receiver keys a Bearer delivery by its `id` and keeps the first one:
// the same id with the same body again is answered as already received.
// A mail is sent under its own message id with a body built only from the
// mail, so reading it twice reaches the Keeper once. "The calendar changed"
// says nothing about which event, so each one takes a fresh UUID.
export function buildAppsScriptExample(url: string, token?: string): string {
  return [
    ...mascDestinationLines(url, token),
    '',
    '// 새 메일을 찾을 때 지난번 확인 시각보다 이만큼 앞부터 다시 봅니다. 늦게 도착한 메일을 놓치지 않으려는 것이고,',
    '// 두 번 본 메일은 MASC가 같은 ID로 알아보고 한 번만 받습니다.',
    'const MAIL_OVERLAP_MS = 10 * 60 * 1000;',
    '',
    'function sendToMasc(id, kind, detail) {',
    '  UrlFetchApp.fetch(MASC_URL, mascPost_(MASC_TOKEN, {',
    '    id: id,',
    '    account: Session.getEffectiveUser().getEmail(),',
    '    kind: kind,',
    '    detail: detail,',
    '  }));',
    '}',
    '',
    '// 캘린더 일정이 생기거나 바뀌거나 지워지면 부릅니다. Google은 어느 일정인지 알려주지 않습니다.',
    'function onCalendarChanged(e) {',
    "  sendToMasc(Utilities.getUuid(), 'calendar_changed', {",
    '    calendar_id: e.calendarId,',
    '    changed_at: new Date().toISOString(),',
    '  });',
    '}',
    '',
    '// 5분마다 받은편지함에 새로 온 메일을 한 통씩 보냅니다. 메일함의 라벨이나 읽음 표시는 건드리지 않습니다.',
    'function checkNewMail() {',
    '  const store = PropertiesService.getUserProperties();',
    '  const startedAt = Date.now();',
    "  let anchor = Number(store.getProperty('masc_mail_checked_at') || store.getProperty('masc_mail_first_check_at'));",
    '  if (!anchor) {',
    '    // 첫 조회가 실패해도 다음 실행이 같은 구간에서 다시 시작합니다.',
    '    anchor = startedAt;',
    "    store.setProperty('masc_mail_first_check_at', String(anchor));",
    '  }',
    '  const since = anchor - MAIL_OVERLAP_MS;',
    '  const me = Session.getEffectiveUser().getEmail();',
    "  const query = 'in:inbox after:' + Math.floor(since / 1000);",
    '  const pageSize = 20;',
    '  for (let offset = 0; ; offset += pageSize) {',
    '    const threads = GmailApp.search(query, offset, pageSize);',
    '    threads.forEach(function (thread) {',
    '      thread.getMessages().forEach(function (message) {',
    '        if (!message.isInInbox() || message.getDate().getTime() <= since) return;',
    "        sendToMasc('gmail:' + me + ':' + message.getId(), 'new_mail', {",
    '          subject: message.getSubject(),',
    '          from: message.getFrom(),',
    '          received_at: message.getDate().toISOString(),',
    '          link: thread.getPermalink(),',
    '        });',
    '      });',
    '    });',
    '    if (threads.length < pageSize) break;',
    '  }',
    "  store.setProperty('masc_mail_checked_at', String(startedAt));",
    '}',
    '',
    '// 처음 한 번 실행하세요. 다시 실행해도 이 두 트리거는 하나씩만 남습니다.',
    'function installTriggers() {',
    "  const handlers = ['onCalendarChanged', 'checkNewMail'];",
    '  ScriptApp.getProjectTriggers().forEach(function (trigger) {',
    '    if (handlers.indexOf(trigger.getHandlerFunction()) >= 0) ScriptApp.deleteTrigger(trigger);',
    '  });',
    '  const me = Session.getEffectiveUser().getEmail();',
    "  ScriptApp.newTrigger('onCalendarChanged').forUserCalendar(me).onEventUpdated().create();",
    "  ScriptApp.newTrigger('checkNewMail').timeBased().everyMinutes(5).create();",
    '}',
  ].join('\n')
}
