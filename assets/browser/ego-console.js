function mascConsoleArgText(arg) {
  if (arg === null || typeof arg !== 'object' || typeof arg.type !== 'string') return null;
  if (arg.type === 'string') return typeof arg.value === 'string' ? arg.value : null;
  if (arg.type === 'undefined') return 'undefined';
  if (typeof arg.description === 'string') return arg.description;
  if (typeof arg.unserializableValue === 'string') return arg.unserializableValue;
  if ('value' in arg) return String(arg.value);
  return null;
}
// A text keeps at most textBytes UTF-8 bytes and is cut where a character
// starts; the round trip also turns a lone surrogate into U+FFFD.
function mascConsoleCut(text) {
  const bytes = new TextEncoder().encode(text);
  let end = bytes.length, cut = false;
  if (end > mascConsoleRules.textBytes) {
    end = mascConsoleRules.textBytes;
    while (end > 0 && (bytes[end] & 0xc0) === 0x80) end--;
    cut = true;
  }
  return {text: new TextDecoder().decode(bytes.subarray(0, end)), cut};
}
// The arguments are joined by a space as CDP describes them; a format
// specifier such as %s is not applied.
function mascConsoleEntry(event) {
  const params = event.params;
  if (params === null || typeof params !== 'object' || typeof params.timestamp !== 'number' || !Number.isFinite(params.timestamp))
    return {malformed: 'no timestamp'};
  let kind, level, parts;
  if (event.method === 'Runtime.consoleAPICalled') {
    if (typeof params.type !== 'string' || params.type === '' || !Array.isArray(params.args)) return {malformed: 'no type or args'};
    kind = 'console'; level = params.type; parts = params.args.map(mascConsoleArgText);
  } else {
    const details = params.exceptionDetails;
    if (details === null || typeof details !== 'object' || typeof details.text !== 'string') return {malformed: 'no exceptionDetails text'};
    kind = 'javascript'; level = 'error';
    parts = details.exception === undefined ? [details.text] : [details.text, mascConsoleArgText(details.exception)];
  }
  if (parts.includes(null)) return {malformed: 'an argument CDP does not describe'};
  const text = mascConsoleCut(parts.join(' '));
  return {entry: {type: kind, level, text: text.text, textCut: text.cut, timestamp: Math.floor(params.timestamp)}};
}
async function mascConsoleRead(page, reason) {
  const capture = {methods: ['Runtime.consoleAPICalled', 'Runtime.exceptionThrown', 'Runtime.executionContextCreated',
    'Runtime.executionContextDestroyed', 'Runtime.executionContextsCleared'], events: []};
  try { await mascDrainPage(page); }
  catch (error) { return {ok: false, before: true, error: "the tab's events were not read: " + reason(error)}; }
  const offAt = Date.now();
  try { await page.cdp('egoAutomated.disable'); }
  catch (error) { return {ok: false, before: true, error: "ego's console hiding was not turned off: " + reason(error)}; }
  let failure = null, restoreError = null;
  try {
    await page.cdp('Runtime.disable');
    await page.cdp('Runtime.enable');
    await mascDrainPage(page, capture);
  } catch (error) { failure = reason(error); }
  try { await page.cdp('egoAutomated.enable'); } catch (error) { restoreError = reason(error); }
  const offMs = Date.now() - offAt;
  // Replayed events still on their way when the hiding came back on are
  // taken by a second drain.
  if (failure === null) {
    try { await mascDrainPage(page, capture); } catch (error) { failure = reason(error); }
  }
  // Hiding that is on again leaves nothing changed, so the failure is one
  // before any effect; hiding left off is not.
  if (failure !== null)
    return restoreError === null
      ? {ok: false, before: true, error: "the tab's console was not read: " + failure + "; ego's console hiding was off for " + offMs + " ms and is on again"}
      : {ok: false, error: "the tab's console was not read: " + failure + "; ego's console hiding was not turned back on: " + restoreError};
  const entries = [];
  let malformed = 0, lastMalformed = null;
  for (const event of capture.events) {
    if (event.method !== 'Runtime.consoleAPICalled' && event.method !== 'Runtime.exceptionThrown') continue;
    const read = mascConsoleEntry(event);
    if (read.entry !== undefined) entries.push(read.entry);
    else { malformed++; lastMalformed = event.method + ': ' + read.malformed; }
  }
  // The newest entries go into the answer, within the entry limit and within
  // answerUnits UTF-16 units of JSON, so escaped control characters still
  // cross the connection.
  let units = 0, kept = 0;
  while (kept < entries.length && kept < mascConsoleRules.entries) {
    const size = JSON.stringify(entries[entries.length - 1 - kept]).length + 1;
    if (units + size > mascConsoleRules.answerUnits) break;
    units += size; kept++;
  }
  const hiding = restoreError === null ? {offMs, restored: true} : {offMs, restored: false, error: restoreError};
  return {ok: true, value: {entries: entries.slice(entries.length - kept), dropped: entries.length - kept,
    malformedEvents: {count: malformed, last: lastMalformed}, hiding}};
}
