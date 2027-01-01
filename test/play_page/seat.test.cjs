// Who holds the controller, whom it can be handed to, and a seat read that is late.
const assert = require('node:assert/strict');
const test = require('node:test');
const {
  pngOf, RED, pictureResponse, activity, seatOf, seat, roster, PARTICIPANTS_PATH, frame, layout, response,
  gameReply, fixture, normalReply, stall,
} = require('./fixture.cjs');

const BLACK = pngOf(1, 1, [0, 0, 0]);

test('the first observed handoff refreshes controller authority before the idle interval', async () => {
  let finishFrame, seats = 0;
  const page = fixture(request => {
    if (request.url === '/api/v1/play/seat') return response(++seats === 1 ? seat : seatOf({ controller:'operator' }));
    if (request.url.includes('dos_capture')) return new Promise(resolve => { finishFrame = () => resolve(response(frame)); });
    return gameReply(request);
  });
  await page.settle();
  assert.equal(seats, 1);
  assert.equal(page.padButton.disabled, false);
  finishFrame();
  await page.settle();
  assert.equal(seats, 2, 'new observed authority is fetched without advancing the poll clock');
  assert.equal(page.padButton.disabled, true);
  assert.match(page.get('turn').textContent, /operator/);
});

for (const [name, refusal, control] of [
  ['changed program', { code: 'program_changed', error: '게임이 바뀌었어요. 패드를 다시 확인해 주세요.' }, 'pad'],
  ['denied handoff', { ok: false, message: '초대된 참여자에게만 넘길 수 있어요.' }, 'pass'],
]) {
  test(`a refused ${name} displays its explanation after refreshing the seat`, async () => {
    let refused = false;
    const page = fixture(({ url, method }) => {
      if (method === 'POST') { refused = true; return response(refusal, 409); }
      if (url === '/api/v1/play/seat') return response(seat);
      if (url === '/api/v1/play/pad') return response(layout);
      return gameReply({ url });
    });
    await page.settle();
    if (control === 'pad') page.padButton.handlers.click();
    else {
      page.get('pass-to').value = 'operator';
      page.get('pass').handlers.click();
    }
    await page.settle();
    assert.equal(refused, true, 'the input reaches the server');
    assert.equal(page.get('status').textContent, refusal.message || refusal.error);
    assert.match(page.get('turn').textContent, /내 차례/);
  });
}

test('a failed seat read retries without a new move and restores playable controls', async () => {
  let seatReads = 0;
  const page = fixture(({ url, method, body }) => {
    if (url === '/api/v1/play/seat') return ++seatReads <= 2
      ? response({}, 503) : response(seat);
    if (url === '/api/v1/play/pad') return response(layout);
    if (method === 'POST') return normalReply({ url, method, body });
    return response(url.includes('since=') ? { ...frame, state: 'unchanged' } : frame);
  });
  await page.settle();
  assert.match(page.get('status').textContent, /자리/);
  assert.equal(seatReads, 2, 'first activity immediately retries the initial failed read');
  assert.equal(page.padButton.disabled, true);
  await page.snapshotChanged();
  assert.equal(seatReads, 3, 'retry the same activity after the seat recovers');
  assert.match(page.get('turn').textContent, /내 차례/);
  assert.equal(page.get('status').textContent, '');
  assert.equal(page.get('pad').hidden, false);
  page.padButton.handlers.click();
  await page.settle();
  assert.deepEqual(page.requests.find(r => r.method === 'POST'), {
    url: '/api/v1/play/pad', authorization: 'Bearer fixture-token', method: 'POST',
    body: { button: 'BTN_SOUTH', saves_name: 'game', expected_revision:layout.revision },
  });
});

test('a failed seat request after an input retries while the activity feed is unchanged', async () => {
  let afterInput = false;
  let failSeat = false;
  const page = fixture(({ url, method, body }) => {
    if (method === 'POST') { afterInput = true; failSeat = true; return normalReply({ url, method, body }); }
    if (url === '/api/v1/play/seat') {
      if (failSeat) { failSeat = false; throw new Error('connection closed'); }
      return response(afterInput ? seatOf({ controller: 'operator' }) : seat);
    }
    if (url === '/api/v1/play/pad') return response(layout);
    return response(url.includes('since=') ? { ...frame, state: 'unchanged' } : frame);
  });
  await page.settle();
  page.get('pass-to').value = 'operator';
  page.get('pass').handlers.click();
  await page.settle();
  assert.match(page.get('status').textContent, /자리 정보를 읽지 못/);
  assert.doesNotMatch(page.get('status').textContent, /보내지 못/);
  await page.snapshotChanged();
  assert.match(page.get('turn').textContent, /operator.*차례/);
  assert.equal(page.get('status').textContent, '');
});

test('choosing a handoff discovers an invite added while the machine stays idle', async () => {
  let invited = false;
  const page = fixture(({ url, method, body }) => {
    if (url === '/api/v1/play/seat') return response(seat);
    if (url === PARTICIPANTS_PATH) return response(invited
      ? { participants: [...roster.participants, 'newplayer'] } : roster);
    if (url === '/api/v1/play/pad') return response(layout);
    if (method === 'POST') return normalReply({ url, method, body });
    return response(url.includes('since=') ? { ...frame, state: 'unchanged' } : frame);
  });
  await page.settle();
  const select = page.get('pass-to');
  select.value = 'operator';
  invited = true;
  await page.machineChanged(300);
  assert.equal(select.options.some(option => option.value === 'newplayer'), false);
  select.handlers.focus?.();
  await page.settle();
  assert.equal(select.value, 'operator', 'a still-valid selection survives refresh');
  assert.equal(select.options.some(option => option.value === 'newplayer'), true);
  select.value = 'newplayer';
  page.get('pass').handlers.click();
  await page.settle();
  assert.deepEqual(page.requests.find(request => request.method === 'POST'), {
    url: '/api/v1/dos/pass', authorization: 'Bearer fixture-token', method: 'POST', body: { to: 'newplayer' },
  });
});

test('an older seat response cannot overwrite a newer poll result', async () => {
  let defer = false;
  let currentSeat = seat;
  const pending = [];
  const page = fixture(({ url }) => {
    if (url === '/api/v1/play/seat') return defer
      ? new Promise(resolve => pending.push(resolve)) : response(currentSeat);
    if (url === '/api/v1/play/pad') return response(layout);
    return response(url.includes('since=') ? { ...frame, state: 'unchanged' } : frame);
  });
  await page.settle();
  defer = true;
  page.get('pass-to').handlers.focus?.();
  const poll = page.snapshotChanged();
  await page.settle();
  assert.equal(pending.length, 2);
  currentSeat = seatOf({ controller: 'operator' });
  pending[1](response(currentSeat));
  await poll;
  pending[0](response(seatOf({ machine: false, controller: null, saves_name: null })));
  await page.settle();
  assert.match(page.get('turn').textContent, /operator.*차례/);
  assert.equal(page.get('pass').disabled, true, 'another player holds the controller');
  defer = false;
  await page.snapshotChanged();
  assert.match(page.get('turn').textContent, /operator.*차례/);
});

test('machine invalidations leave the handoff roster until a seat invalidation', async () => {
  let rosterReads = 0;
  const page = fixture(request => {
    if (request.url === PARTICIPANTS_PATH) { rosterReads++; return response(roster); }
    return gameReply(request);
  });
  await page.settle(); const initial = rosterReads;
  await page.machineChanged(300); await page.machineChanged(300);
  assert.equal(rosterReads, initial);
  await page.seatsChanged(); assert.equal(rosterReads, initial + 1);
});

test('new roster invalidations share a slow read and retain one fresh follow-up', async () => {
  const pending = [];
  const page = fixture(({ url }) => {
    if (url === PARTICIPANTS_PATH) return new Promise(resolve => pending.push(resolve));
    return gameReply({ url });
  });
  await page.settle();
  page.get('pass-to').handlers.focus?.();
  await page.settle();
  await page.seatsChanged(); await page.seatsChanged();
  assert.equal(pending.length, 1, 'a healthy read is not starved by repeated notifications');
  pending[0](response({ participants: ['minsu', 'operator'] }));
  await page.settle();
  assert.equal(pending.length, 2, 'one follow-up observes all the invalidations');
  pending[1](response({ participants: ['minsu', 'operator', 'newplayer'] }));
  await page.settle();
  assert.equal(page.get('pass-to').options.some(option => option.value === 'newplayer'), true);
});

test('reopening a focused handoff selector refreshes new invites once per opening', async () => {
  let invited = false;
  let seatReads = 0;
  const page = fixture(({ url }) => {
    if (url === '/api/v1/play/seat') {
      seatReads += 1;
      return response(seat);
    }
    if (url === PARTICIPANTS_PATH) return response(invited
      ? { participants: [...roster.participants, 'newplayer'] } : roster);
    if (url === '/api/v1/play/pad') return response(layout);
    return response(frame);
  });
  await page.settle();
  const select = page.get('pass-to');
  const before = seatReads;
  select.handlers.pointerdown?.();
  select.handlers.focus?.();
  await page.settle();
  assert.equal(seatReads, before + 1, 'pointer plus focus share a read');
  invited = true;
  select.handlers.pointerdown?.();
  await page.settle();
  assert.equal(select.options.some(option => option.value === 'newplayer'), true);
  const reopened = seatReads;
  select.handlers.keydown?.({ key: 'ArrowDown' });
  await page.settle();
  assert.equal(seatReads, reopened + 1, 'keyboard reopening refreshes too');
});

test('an unreadable controller disables moves and recovers without new machine activity', async () => {
  let unreadable = false;
  const page = fixture(({ url, method, body }) => {
    if (url === '/api/v1/play/seat') return response(unreadable
      ? seatOf({ controller: null, saves_name: null, controller_error: 'DOS save unreadable' })
      : seatOf({ controller: 'operator' }));
    if (url === '/api/v1/play/pad') return response(layout);
    if (method === 'POST') return normalReply({ url, method, body });
    return response(url.includes('since=') ? { ...frame, state: 'unchanged' } : frame);
  });
  await page.settle();
  assert.match(page.get('turn').textContent, /operator.*차례/);
  unreadable = true;
  page.get('pass-to').handlers.focus();
  await page.settle();
  assert.match(page.get('turn').textContent, /조종권을 확인하지 못/);
  assert.doesNotMatch(page.get('turn').textContent, /비어 있/);
  assert.equal(page.get('status').textContent, 'DOS save unreadable');
  assert.equal(page.padButton.disabled, true);
  assert.equal(page.get('pass').disabled, true);
  page.padButton.handlers.click();
  await page.settle();
  assert.equal(page.requests.some(request => request.method === 'POST'), false);
  await page.snapshotChanged();
  assert.equal(page.get('pass').disabled, true, 'an unchanged frame cannot clear the read failure');
  unreadable = false;
  await page.snapshotChanged();
  assert.match(page.get('turn').textContent, /operator.*차례/);
  assert.equal(page.get('status').textContent, '');
  assert.equal(page.get('pass').disabled, true, 'another player holds the controller');
  assert.equal(page.padButton.disabled, true, 'another player holds the controller');
});

for (const [name, fail] of [
  ['HTTP failure', () => response({}, 502)],
  ['malformed seat', () => response(seatOf({ machine: 'true' }))],
  ['seat that does not say whose turn it is', () => response({ ...seat, turn: undefined })],
  ['seat that does not say whether this guest may move', () => response({ ...seat, can_move: undefined })],
  ['invalid JSON', () => ({ status: 200, json: async () => { throw new SyntaxError('invalid JSON'); } })],
  ['transport failure', () => { throw new Error('connection closed'); }],
]) {
  test(`a ${name} after a valid seat prevents input until ownership is readable again`, async () => {
    let unreadable = false;
    const page = fixture(({ url, method, body }) => {
      if (url === '/api/v1/play/seat') return unreadable ? fail() : response(seat);
      if (url === '/api/v1/play/pad') return response(layout);
      if (method === 'POST') return normalReply({ url, method, body });
      return response(url.includes('since=') ? { ...frame, state: 'unchanged' } : frame);
    });
    await page.settle();
    assert.equal(page.padButton.disabled, false);
    unreadable = true;
    page.get('pass-to').handlers.focus();
    await page.settle();
    assert.match(page.get('turn').textContent, /조종권을 확인하지 못/);
    assert.equal(page.padButton.disabled, true);
    assert.equal(page.get('pass').disabled, true);
    page.padButton.handlers.click();
    await page.settle();
    assert.equal(page.requests.some(request => request.method === 'POST'), false);
    await page.snapshotChanged();
    assert.equal(page.padButton.disabled, true, 'the unchanged frame cannot restore unread ownership');
    unreadable = false;
    await page.snapshotChanged();
    assert.match(page.get('turn').textContent, /내 차례/);
    assert.equal(page.padButton.disabled, false);
    assert.equal(page.get('status').textContent, '');
    page.padButton.handlers.click();
    await page.settle();
    assert.equal(page.requests.filter(request => request.method === 'POST').length, 1);
  });
}

test('another controller permits observation but no keyboard, pad or handoff mutation', async () => {
  const page = fixture(request => request.url === '/api/v1/play/seat'
    ? response(seatOf({ controller: 'operator' })) : normalReply(request));
  await page.settle();
  page.padButton.handlers.click();
  page.get('pass').handlers.click();
  page.get('text').value = '123';
  page.get('send-text').handlers.click();
  await page.settle();
  assert.equal(page.requests.some(request => request.method === 'POST'), false);
  assert.equal(page.get('text').value, '123');
  assert.ok(page.rendered.length > 0);
});

for (const [turn, controller, can_move, says] of [
  ['nobody', null, true, /비어 있/],
  ['you', 'minsu', true, /내 차례/],
  ['departed', 'operator', true, /떠났/],
  ['another', 'operator', false, /operator 님 차례/],
  // The page takes the server's word and compares no names.
  ['another', 'minsu', false, /minsu 님 차례/],
  ['you', 'operator', true, /내 차례/],
]) {
  test(`the page offers a key when the server says so: ${turn}, held by ${controller}`, async () => {
    const page = fixture(request => request.url === '/api/v1/play/seat'
      ? response({ ...seat, controller, turn, can_move }) : normalReply(request));
    await page.settle();
    assert.match(page.get('turn').textContent, says);
    assert.equal(page.padButton.disabled, !can_move);
    page.padButton.handlers.click();
    await page.settle();
    assert.equal(page.requests.filter(request => request.method === 'POST').length, can_move ? 1 : 0);
  });
}

test('a departed holder becomes recoverable without any machine activity', async () => {
  let departed = false;
  const page = fixture(request => request.url === '/api/v1/play/seat'
    ? response(seatOf({ controller: 'operator', departed }))
    : normalReply(request));
  await page.settle();
  assert.equal(page.padButton.disabled, true);
  departed = true;
  await page.snapshotChanged();
  assert.equal(page.padButton.disabled, false, 'the authoritative seat allows the next recovery move');
  assert.match(page.get('turn').textContent, /떠났/);
  page.padButton.handlers.click();
  await page.settle();
  assert.equal(page.requests.filter(request => request.method === 'POST').length, 1);
});

test('new machine activity and target selection refresh seats within the idle scan interval', async () => {
  let currentActivity = activity;
  const page = fixture(request => request.url === '/api/v1/play/seat'
    ? response(seatOf({ controller:'operator' }))
    : request.url.includes('/lane-addons/live') ? response({ ...frame, activity:currentActivity }) : normalReply(request));
  await page.settle();
  const seats = () => page.requests.filter(request => request.url === '/api/v1/play/seat').length;
  const initial = seats();
  currentActivity = [{ at:2, who:'operator', action:'pass minsu' }];
  await page.machineChanged(300);
  assert.equal(seats(), initial + 1, 'new machine activity immediately refreshes authority');
  await page.machineChanged(300);
  assert.equal(seats(), initial + 1, 'an unchanged activity does not bypass the scan interval');
  page.get('pass-to').handlers.focus();
  await page.settle();
  assert.equal(seats(), initial + 2, 'target selection also refreshes immediately');
});

test('new activity updates controller ownership immediately inside the recovery interval', async () => {
  let controller = 'operator', version = 1;
  const page = fixture(request => request.url === '/api/v1/play/seat'
    ? response(seatOf({ controller })) : request.url.includes('/live?')
      ? response({ ...frame, activity:[{ at:version, who:controller, action:'handoff' }] }) : normalReply(request));
  await page.settle();
  const reads = () => page.requests.filter(request => request.url === '/api/v1/play/seat').length;
  const before = reads();
  controller = 'minsu'; version += 1;
  await page.machineChanged(300);
  assert.equal(reads(), before + 1);
  assert.equal(page.padButton.disabled, false, 'new owner becomes playable before five seconds');
  controller = 'operator'; version += 1;
  await page.machineChanged(300);
  assert.equal(reads(), before + 2);
  assert.equal(page.padButton.disabled, true, 'previous owner is disabled on the next changed frame');
  await page.machineChanged(4999);
  assert.equal(reads(), before + 2, 'unchanged observer recovery keeps its cadence');
  await page.seatsChanged();
  assert.equal(reads(), before + 3, 'seat invalidation reports idle departure');
});

test('a delayed pre-unload seat cannot restore old game controls', async () => {
  // The first no-machine observation retires the pre-unload read and starts a
  // fresh one, which reports no machine; participation comes from that read.
  let finish, seatReads = 0;
  const page = fixture(request => request.url === '/api/v1/play/seat'
    ? (++seatReads === 1 ? new Promise(resolve => { finish = resolve; })
      : response(seatOf({ machine:false, saves_name:null })))
    : request.url.includes('/lane-addons/live') ? response({ state:'no_machine', activity:[] }) : gameReply(request));
  await page.settle();
  finish(response(seat));
  await page.settle();
  assert.equal(page.get('send-text').disabled, true);
  assert.equal(page.get('pad').hidden, true);
  assert.match(page.get('turn').textContent, /켜진 게임이 없/);
  assert.equal(page.get('chat-text').disabled, false, 'connected authority still updates independently');
});

test('activity during a slow seat read preserves it and coalesces one follow-up', async () => {
  let reads = 0, version = 1, finish, slowSignal;
  const page = fixture((request, signal) => {
    if (request.url === '/api/v1/play/seat') {
      if (++reads === 2) {
        slowSignal = signal;
        return new Promise(resolve => { finish = () => resolve(response(seatOf({ controller:'operator' }))); });
      }
      return response(seatOf({ controller:version === 1 ? 'operator' : 'minsu' }));
    }
    if (request.url.includes('/live?')) return response({ ...frame, activity:[{at:version, who:'operator', action:'move'}] });
    return gameReply(request);
  });
  await page.settle();
  version += 1;
  await page.machineChanged(300);
  version += 1;
  await page.machineChanged(300);
  assert.equal(slowSignal.aborted, false, 'ordinary invalidations do not starve a healthy response');
  assert.equal(reads, 2);
  finish();
  await page.settle();
  assert.equal(page.padButton.disabled, false);
});

test('a stream reset replaces a stalled seat read without accepting late auth failure', async () => {
  let reads = 0, finish, slowSignal;
  const page = fixture((request, signal) => {
    if (request.url === '/api/v1/play/seat' && ++reads === 2) {
      slowSignal = signal;
      return new Promise(resolve => { finish = () => resolve(response({}, 401)); });
    }
    return gameReply(request);
  });
  await page.settle();
  const frames = page.rendered.length;
  await page.snapshotChanged();
  assert.equal(slowSignal.aborted, false);
  await page.breakObservation(); await page.reconnect();
  assert.equal(slowSignal.aborted, true);
  assert.equal(reads, 3);
  assert.ok(page.rendered.length > frames);
  finish();
  await page.settle();
  assert.equal(page.padButton.disabled, false);
  assert.equal(page.get('chat-text').disabled, false);
});

test('seat authority keeps its own cadence while the live frame request never answers', async () => {
  let current = seat;
  const page = fixture(request => {
    if (request.url.startsWith('/api/v1/lane-addons/live')) return new Promise(() => {});
    if (request.url === '/api/v1/play/seat') return response(current);
    if (request.url === '/api/v1/play/pad') return response(layout);
    return normalReply(request);
  });
  await page.settle();
  const seatReads = () => page.requests.filter(r => r.url === '/api/v1/play/seat').length;
  assert.equal(page.streamCount, 1, 'SSE authority remains live while a frame GET waits');
  assert.equal(page.padButton.disabled, false);
  const before = seatReads();
  // Another tab disconnected this invitation; no frame response will say so.
  current = seatOf({ connected: false });
  await page.seatsChanged();
  assert.equal(seatReads(), before + 1, 'authority is read without a live response');
  assert.equal(page.padButton.disabled, true, 'controls follow the new authority');
  current = seat;
  await page.seatsChanged();
  assert.equal(seatReads(), before + 2, 'the cadence continues');
  assert.equal(page.padButton.disabled, false);
});

test('a stream reset recovers stalled authority without machine activity', async () => {
  let stalled;
  let hold = false;
  const page = fixture((request, signal) => {
    if (request.url === '/api/v1/play/seat') {
      if (hold && !stalled) { stalled = signal; return new Promise(() => {}); }
      return response(seat);
    }
    if (request.url === '/api/v1/play/pad') return response(layout);
    if (request.url === PARTICIPANTS_PATH) return response(roster);
    return response(frame);
  });
  await page.settle();
  hold = true;
  await page.seatsChanged();
  const reads = page.requests.filter(r => r.url === '/api/v1/play/seat').length;
  await page.seatsChanged();
  assert.equal(stalled.aborted, false, 'a source event leaves the healthy pending read intact');
  await page.breakObservation(); await page.reconnect();
  await page.settle();
  assert.equal(stalled.aborted, true);
  assert.equal(page.requests.filter(r => r.url === '/api/v1/play/seat').length, reads + 1);
  assert.equal(page.get('send-text').disabled, false);
});

test('a stalled periodic seat read cannot stop live frames or admit stale controls', async () => {
  let seatReads = 0;
  let liveReads = 0;
  let resumeSeat;
  const heldSeat = new Promise(resolve => { resumeSeat = resolve; });
  const page = fixture(({ url, method, body }) => {
    if (url === PARTICIPANTS_PATH) return response(roster);
    if (url === '/api/v1/play/seat') {
      seatReads += 1;
      return seatReads === 3 ? heldSeat
        : response(seatReads > 3 ? seatOf({ controller: 'operator' }) : seat);
    }
    if (url === '/api/v1/play/pad') return response(layout);
    if (method === 'POST') return normalReply({ url, method, body });
    liveReads += 1;
    return response({ ...frame, change_count: liveReads,
      activity: [{ at: liveReads, who: 'operator', action: 'frame-' + liveReads }] });
  }, { screenReply: () => pictureResponse(liveReads >= 3 ? BLACK : RED) });
  await page.settle();
  assert.match(page.get('turn').textContent, /내 차례/);
  await page.seatsChanged();
  const before = liveReads;
  await page.machineChanged(300);
  await page.machineChanged(300);
  assert.equal(liveReads, before + 2, 'subsequent live polls keep completing');
  assert.equal(page.streamCount, 1, 'the live loop schedules its next frame');
  assert.deepEqual(page.rendered.at(-1), [0, 0, 0, 255]);
  assert.equal(page.get('activity').children[0].textContent, 'operator · frame-' + liveReads);
  page.padButton.handlers.click();
  await page.settle();
  assert.equal(page.requests.some(r => r.method === 'POST'), false, 'stale seat cannot authorize input');
  resumeSeat(response(seat));
  await page.settle();
  await page.settle();
  await page.seatsChanged();
  assert.match(page.get('turn').textContent, /operator.*차례/, 'old seat cannot restore stale control');
});

for (const replacement of ['eject then replacement', 'direct incarnation replacement']) {
  test('a stalled old seat cannot block fresh authority after ' + replacement, async () => {
    let phase = 'A';
    let seatReads = 0;
    let releaseOld;
    const oldSeat = new Promise(resolve => { releaseOld = resolve; });
    const page = fixture(({ url }) => {
      if (url === PARTICIPANTS_PATH) return response(roster);
      if (url === '/api/v1/play/seat') {
        seatReads += 1;
        if (seatReads === 3) return oldSeat;
        return response(seatOf({ machine: phase !== 'empty',
          saves_name: phase === 'empty' ? null : phase === 'B' ? 'program-B' : seat.saves_name,
          controller: phase === 'B' ? 'operator' : seat.controller }));
      }
      if (url === '/api/v1/play/pad') return response({ ...layout,
        saves_name: phase === 'B' ? 'program-B' : seat.saves_name });
      if (phase === 'empty') return response({ state: 'no_machine', activity: [] });
      return response({ ...frame, incarnation: phase === 'B' ? 'machine-B' : 'machine-A',
        // Keep the activity identical: incarnation itself must revoke A.
        activity });
    });
    await page.settle();
    await page.snapshotChanged();
    assert.equal(seatReads, 3, 'old A periodic seat response is held');
    if (replacement === 'eject then replacement') {
      phase = 'empty';
      await page.machineChanged(300);
      assert.equal(page.get('pad').hidden, true);
    }
    phase = 'B';
    await page.machineChanged(300);
    assert.match(page.get('turn').textContent, /operator.*차례/);
    const observed = seatReads;
    assert.ok(observed > 3, 'replacement requested its own authority before old GET settled');
    await page.snapshotChanged();
    assert.equal(seatReads, observed + 1, 'new owner keeps periodic authority refresh enabled');
    releaseOld(replacement === 'eject then replacement' ? response({}, 401) : response(seat));
    await page.settle();
    assert.match(page.get('turn').textContent, /operator.*차례/, 'late A cannot restore control');
  });
}

test('held initial seat authority cannot block first or subsequent live observations', async () => {
  let seatReads = 0;
  let liveReads = 0;
  const held = new Promise(() => {});
  const page = fixture(({ url }) => {
    if (url === '/api/v1/play/seat') { seatReads += 1; return held; }
    if (url === '/api/v1/play/pad') return response(layout);
    if (url === PARTICIPANTS_PATH) return response(roster);
    liveReads += 1;
    return response({ ...frame, change_count: liveReads,
      activity: [{ at: liveReads, who: 'operator', action: 'initial-frame-' + liveReads }] });
  });
  await page.settle();
  assert.equal(liveReads, 1, 'first frame does not wait for unread authority');
  // Discovering the first actual machine incarnation retires the boot read
  // and owns one new authority request; subsequent ticks coalesce that owner.
  assert.equal(seatReads, 2);
  await page.machineChanged(300);
  await page.snapshotChanged();
  assert.equal(liveReads, 3);
  assert.equal(seatReads, 2, 'ordinary observations cannot starve the current authority read');
  assert.equal(page.streamCount, 1);
  assert.deepEqual(page.rendered.at(-1), [255, 0, 0, 255]);
  assert.equal(page.get('activity').children[0].textContent, 'operator · initial-frame-3');
  page.padButton.handlers.click();
  page.get('pass').handlers.click();
  page.get('text').value = 'unread authority draft';
  page.get('send-text').handlers.click();
  await page.settle();
  assert.equal(page.requests.some(request => request.method === 'POST'), false);
  assert.equal(page.get('text').value, 'unread authority draft');
});

test('new activity while seat authority is pending rejects the old snapshot and immediately rereads', async () => {
  let seatReads = 0;
  let releaseOld;
  let releaseFresh;
  let currentActivity = activity;
  const old = new Promise(resolve => { releaseOld = resolve; });
  const fresh = new Promise(resolve => { releaseFresh = resolve; });
  const page = fixture(({ url }) => {
    if (url === PARTICIPANTS_PATH) return response(roster);
    if (url === '/api/v1/play/seat') {
      seatReads += 1;
      if (seatReads === 3) return old;
      if (seatReads === 4) return fresh;
      return response(seat);
    }
    if (url === '/api/v1/play/pad') return response(layout);
    return response({ ...frame, activity: currentActivity });
  });
  await page.settle();
  await page.seatsChanged();
  currentActivity = [{ at: 2, who: 'operator', action: 'pass operator' }];
  await page.machineChanged(300);
  assert.equal(seatReads, 3, 'new authority leaves one follow-up without starving the current read');
  releaseOld(response(seat));
  await page.settle();
  assert.equal(seatReads, 4, 'settlement starts the retained follow-up before another live tick');
  assert.equal(page.padButton.disabled, true, 'old snapshot never re-enables controls');
  page.padButton.handlers.click();
  await page.settle();
  assert.equal(page.requests.some(r => r.method === 'POST'), false);
  releaseFresh(response(seatOf({ controller: 'operator' })));
  await page.settle();
  assert.match(page.get('turn').textContent, /operator.*차례/);
});

test('the first no-machine observation retires a held bootstrap seat snapshot', async () => {
  let reads = 0;
  let releaseBoot;
  const boot = new Promise(resolve => { releaseBoot = resolve; });
  const page = fixture(({ url }) => {
    if (url === PARTICIPANTS_PATH) return response(roster);
    if (url === '/api/v1/play/seat') return ++reads === 1 ? boot
      : response(seatOf({ machine: false, controller: null, saves_name: null }));
    if (url === '/api/v1/play/pad') return response(layout);
    return response({ state: 'no_machine', activity: [] });
  });
  await page.settle();
  assert.equal(reads, 2, 'first absent observation owns a fresh seat read');
  assert.equal(page.requests.find(r => r.url === '/api/v1/play/seat').signal.aborted, true);
  releaseBoot(response(seat));
  await page.settle();
  assert.match(page.get('turn').textContent, /켜진 게임이 없/);
  assert.equal(page.get('pad').hidden, true);
  assert.equal(page.padButton.disabled, true);
  assert.equal(page.requests.some(r => r.url === '/api/v1/play/pad'), false);
  await page.machineChanged(300);
  assert.equal(reads, 2, 'repeated absent observations do not constantly retire current authority');
});

test('dirty authority fences a pending seat body before its stale auth refusal can end the connection', async () => {
  let seatReads = 0;
  let releaseBody;
  let currentActivity = activity;
  const storage = new Map();
  const body = new Promise(resolve => { releaseBody = resolve; });
  const page = fixture(({ url }) => {
    if (url === PARTICIPANTS_PATH) return response(roster);
    if (url === '/api/v1/play/seat') return ++seatReads === 3
      ? { status: 401, json: () => body }
      : response(seatOf({ controller: seatReads >= 4 ? 'operator' : seat.controller }));
    if (url === '/api/v1/play/pad') return response(layout);
    return response({ ...frame, activity: currentActivity });
  }, { storage });
  await page.settle();
  await page.snapshotChanged();
  currentActivity = [{ at: 2, who: 'operator', action: 'pass operator' }];
  await page.machineChanged(300);
  releaseBody({ auth_error_code: 'obsolete-seat' });
  await page.settle();
  assert.equal(seatReads, 4);
  assert.equal(storage.get('masc.play.invite'), 'fixture-token');
  assert.match(page.get('turn').textContent, /operator.*차례/);
  assert.equal(page.streamCount, 1);
});

test('opening the handoff picker keeps selection enabled while authority refresh is pending', async () => {
  let hold = false, releaseSeat;
  const page = fixture(request => {
    if (request.url === '/api/v1/play/seat' && hold)
      return new Promise(resolve => { releaseSeat = resolve; });
    return normalReply(request);
  });
  await page.settle();
  const select = page.get('pass-to');
  assert.equal(select.disabled, false);
  hold = true;
  select.disabledChanges = [];
  select.handlers.pointerdown();
  select.handlers.focus();
  assert.equal(select.disabled, false, 'pending refresh cannot cancel the opened native picker');
  assert.equal(select.disabledChanges.includes(true), false, 'refresh never toggles the native picker disabled even transiently');
  assert.equal(page.get('pass').disabled, true, 'the mutation still waits for authority');
  select.value = 'operator';
  releaseSeat(response(seat));
  await page.settle();
  assert.equal(select.value, 'operator');
  assert.equal(page.get('pass').disabled, false);
});

test('a refused disconnect retires a stalled frame seat read so authority polling recovers', async () => {
  let seatReads = 0;
  let heldRequest;
  const page = fixture(request => {
    if (request.url === '/api/v1/play/seat') {
      seatReads += 1;
      if (seatReads === 3) {
        heldRequest = request;
        return new Promise(() => {});
      }
      return response(seat);
    }
    return normalReply(request);
  }, { sessionReply: () => response({ ok: false, message: 'try later' }, 409) });
  await page.settle();
  await page.snapshotChanged();
  assert.equal(seatReads, 3, 'periodic authority is stalled');
  assert.equal(page.padButton.disabled, true);
  await page.get('leave').handlers.click();
  assert.equal(heldRequest.signal.aborted, true, 'departure cancels the obsolete transport');
  await page.snapshotChanged();
  assert.equal(seatReads, 4, 'refused departure cannot leave polls behind the retired promise');
  assert.match(page.get('turn').textContent, /내 차례/);
  assert.equal(page.padButton.disabled, false);
  page.padButton.handlers.click();
  await page.settle();
  assert.ok(page.requests.some(request => request.method === 'POST'
    && request.url === '/api/v1/play/pad'), 'fresh authority admits game input again');
});

test('first no-machine observation retires pending bootstrap authority', async () => {
  let releaseBoot, bootRequest, reads = 0;
  const storage = new Map();
  const page = fixture(request => {
    if (request.url === '/api/v1/play/seat') {
      if (++reads === 1) { bootRequest = request; return new Promise(resolve => { releaseBoot = resolve; }); }
      return response(seatOf({ machine:false, saves_name:null }));
    }
    if (request.url === '/api/v1/play/pad') return response(layout);
    return response({ state:'no_machine', activity:[] });
  }, { storage });
  await page.settle();
  assert.equal(bootRequest.signal.aborted, true, 'unobserved-to-absent retires the bootstrap read');
  assert.equal(reads, 2);
  releaseBoot(response(seat));
  await page.settle();
  assert.equal(page.get('send-text').disabled, true);
  assert.equal(page.get('pad').hidden, true);
  assert.equal(storage.get('masc.play.invite'), 'fixture-token');
});

test('a stream reset aborts a stalled authority transport and starts its follow-up', async () => {
  let seatReads = 0, liveReads = 0, stalled;
  const page = fixture(request => {
    if (request.url === PARTICIPANTS_PATH) return response(roster);
    if (request.url === '/api/v1/play/seat') {
      seatReads += 1;
      if (seatReads === 3) { stalled = request; return stall(request.signal); }
      return response(seat);
    }
    if (request.url === '/api/v1/play/pad') return response(layout);
    if (request.method === 'POST') return normalReply(request);
    liveReads += 1;
    return response({ ...frame, change_count: liveReads,
      activity: [{ at: liveReads, who: 'operator', action: 'frame-' + liveReads }] });
  });
  await page.settle();
  await page.seatsChanged();
  assert.equal(seatReads, 3, 'periodic authority read is stalled');
  assert.equal(stalled.signal.aborted, false);
  await page.machineChanged(300);
  assert.equal(stalled.signal.aborted, false, 'ordinary activity retains a healthy pending response');
  await page.breakObservation(); await page.reconnect();
  assert.equal(stalled.signal.aborted, true, 'reconnect retires the old transport');
  assert.ok(seatReads > 3, 'new authority is read without waiting for the stalled reply');
  assert.equal(page.padButton.disabled, false);
});

for (const status of [401,403]) test(`superseded direct seat ${status} cannot terminate newer authority`, async () => {
  let held;
  let reads=0;
  const f=fixture(({url}) => {
    if(url==='/api/v1/play/seat') { reads++; if(reads===1) return new Promise(resolve => {held=resolve;}); return response(seat); }
    if(url==='/api/v1/play/pad') return response(layout);
    return gameReply({ url });
  });
  await f.settle();
  await f.evaluate('refreshSeat()');
  held(response({error:'expired'},status));
  await f.settle();
  assert.equal(f.evaluate('authRejected'),false);
  assert.equal(f.evaluate('ended'),false);
});

test('continuous unrelated Keeper activity cannot starve a slow valid seat response', async () => {
  let held, finish, hold = false, reads = 0;
  const page = fixture((request, signal) => {
    if (request.url === '/api/v1/play/seat') {
      reads++;
      if (hold) { held = signal; return new Promise(resolve => { finish = () => resolve(response(seat)); }); }
    }
    return gameReply(request);
  });
  await page.settle();
  hold = true;
  await page.seatsChanged();
  const during = reads;
  for (let index = 0; index < 5; index++) await page.keeperChanged('other-keeper-' + (index % 2));
  assert.equal(held.aborted, false);
  assert.equal(reads, during);
  finish(); await page.settle();
  assert.equal(page.padButton.disabled, false, 'unrelated lifecycle hints do not discard this authority');
  assert.equal(reads, during, 'unrelated hints do not leave a permanent authority-read cycle');
  for (let index = 0; index < 5; index++) await page.keeperChanged('other-keeper-' + (index % 2));
  assert.equal(page.padButton.disabled, false);
  assert.equal(reads, during);
});

test('a Keeper holder change during a seat read retains exactly one authority follow-up', async () => {
  let hold = false, finish, recoverable = false, reads = 0;
  const page = fixture(request => {
    if (request.url === '/api/v1/play/seat') {
      reads++;
      if (hold) {
        hold = false;
        return new Promise(resolve => { finish = () => resolve(response(seatOf({ controller:'operator' }))); });
      }
      return response(seatOf({ controller:'operator', departed:recoverable }));
    }
    return gameReply(request);
  });
  await page.settle();
  hold = true; await page.seatsChanged();
  const during = reads;
  recoverable = true; await page.keeperChanged('operator');
  assert.equal(reads, during);
  finish(); await page.settle();
  assert.equal(reads, during + 1);
  assert.equal(page.padButton.disabled, false, 'the related phase change reaches recoverability without a frame event');
  assert.equal(page.requests.some(request => request.method === 'POST'), false);
});
