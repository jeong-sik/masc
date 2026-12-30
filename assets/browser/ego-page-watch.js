// The workflow's side of page-watch.js: a wait until the page is still, and
// the evidence of a click.
async function mascAsk(page, watch, question) {
  const seen = await page.evaluate(pageCall(watch.page, JSON.stringify(question)));
  if (typeof seen?.answer !== 'string')
    throw new Error(seen?.pageError ?? 'the page answered outside its answer frame');
  return JSON.parse(seen.answer);
}
// Whether a new document is on its way to the page. Until it arrives the SDK
// holds every question to the page, and after its own time limit it stops that
// navigation, so nothing is asked then. The page's target ID is the ID of its
// main frame.
const mascLeaving = (page, open) =>
  open.some(row => row.type === 'Document' && row.frame === page.targetId);
// Still means that for watch.windowMs nothing on the page changed, scrolled or
// animated, and nothing it draws from was on its way. A shorter wait has no
// time to see that much, so it asks for as much as it has. Running out of time
// is an answer that says what was moving, not a failure.
async function mascQuiet(page, watch, limitMs) {
  const asked = performance.now(), windowMs = Math.min(watch.windowMs, limitMs);
  let until = null, answered = false, requests = null, networkAt = asked;
  for (;;) {
    const last = until !== null && performance.now() >= until;
    let moving = null;
    try {
      const seen = mascPageRequests(await mascDrainPage(page)), {open} = seen;
      if (requests === null || seen.newest !== requests.newest || open.length !== requests.open.length)
        networkAt = performance.now();
      requests = seen;
      const quietFor = performance.now() - networkAt;
      moving = open.length > 0
        ? [open[0].method + ' ' + open[0].url + ' is not finished after ' + (Date.now() - open[0].timestamp) + ' ms'
          + (open.length > 1 ? ', and ' + (open.length - 1) + ' more' : '')]
        : quietFor < windowMs ? ['the page was loading until ' + Math.round(quietFor) + ' ms ago'] : [];
      if (!mascLeaving(page, open)) {
        moving.push(...await mascAsk(page, watch, {ask: 'motion', windowMs,
          first: !answered, last, alone: moving.length === 0}));
        answered = true;
      }
    } catch (error) {
      // Between two documents the page answers nothing, and that is movement
      // too. An error that the SDK names, or that outlasts the wait, is the step's.
      if (last || nativeErrorObservation(error) !== undefined) throw error;
      moving = null;
    }
    until ??= performance.now() + limitMs;
    const waitedMs = Math.round(performance.now() - asked);
    if (moving !== null && moving.length === 0) return {quiet: true, waitedMs};
    if (last) return {quiet: false, waitedMs, still: moving};
    await page.waitForTimeout(Math.max(0, Math.min(watch.everyMs, until - performance.now())));
  }
}
// Has the page write down the next click, and answers where a click at a point
// will fall and on what. A caller that names the viewport it saw wants no
// press in another one, so for it not knowing is a failure. For the rest it is
// an answer, and the click goes on.
async function mascAim(page, watch, {x, y, viewport}) {
  try {
    const {open} = mascPageRequests(await mascDrainPage(page));
    if (!mascLeaving(page, open)) return await mascAsk(page, watch, {ask: 'aim', x, y, viewport});
    const reason = 'a new document was on its way';
    return viewport === undefined ? {unwatched: reason} : {moved: 'nothing was pressed: ' + reason + '; take a new screenshot'};
  } catch (error) {
    if (viewport !== undefined) throw error;
    return {unwatched: String(error?.message ?? error)};
  }
}
// What the page showed of a click that the SDK has already confirmed, so not
// knowing is an answer here and never a failure of the click.
async function mascLanded(page, watch, aimed) {
  if (aimed.unwatched !== undefined) return {outcome: 'unknown', reason: aimed.unwatched};
  try {
    const {open} = mascPageRequests(await mascDrainPage(page));
    if (mascLeaving(page, open)) return {outcome: 'left', ...aimed.point};
    const seen = await mascAsk(page, watch, {ask: 'landed'});
    if (seen === null) return {outcome: 'left', ...aimed.point};
    if (seen.clicked !== null) return {outcome: 'clicked', ...seen.clicked};
    if (seen.pressed !== null) return {outcome: 'pressed', ...seen.pressed};
    return {outcome: 'unseen', ...aimed.point};
  } catch (error) { return {outcome: 'unknown', reason: String(error?.message ?? error)}; }
}
