// The change stream and the picture it announces.
const assert = require('node:assert/strict');
const test = require('node:test');
const {
  decodePng, RED, SCREEN_PATH, pictureResponse, pictureOf, screenNamed, seatOf, seat, roster,
  PARTICIPANTS_PATH, frame, layout, response, gameReply, fixture,
} = require('./fixture.cjs');

const notPng = () => ({ ok: true, status: 200,
  blob: async () => ({ parts: [Buffer.from('not a png')], type: 'image/png' }) });

test('a late DOS frame cannot repaint the selected MSX view', async () => {
  let finish, oldSignal;
  const msx = { ...frame, screen:screenNamed('msx') };
  const page = fixture((request, signal) => {
    if (request.url.includes('dos_capture')) {
      oldSignal = signal;
      return new Promise(resolve => { finish = () => resolve(response(frame)); });
    }
    return request.url.includes('msx_capture') ? response(msx) : gameReply(request);
  });
  await page.settle();
  page.get('machine-view').value = 'msx';
  page.get('machine-view').handlers.change();
  await page.settle();
  assert.equal(oldSignal.aborted, true, 'switching cancels the previous frame request');
  assert.deepEqual(page.rendered, [[0, 255, 0, 255]], 'the new machine renders without waiting for DOS');
  finish();
  await page.settle();
  assert.deepEqual(page.rendered, [[0, 255, 0, 255]], 'the late aborted response does not repaint');
  await page.snapshotChanged();
  assert.equal(page.rendered.length, 2, 'only the replacement poll loop remains');
});

test('a DOS frame still decoding when the view switches to MSX does not paint over it', async () => {
  const held = [];
  const msx = { ...frame, screen:screenNamed('msx') };
  const page = fixture(request => request.url.includes('msx_capture') ? response(msx) : gameReply(request), {
    decode: blob => held.length === 0
      ? new Promise(resolve => held.push(() => resolve(decodePng(blob)))) : decodePng(blob),
  });
  await page.settle();
  assert.equal(held.length, 1, 'the DOS frame is still decoding');
  page.get('machine-view').value = 'msx';
  page.get('machine-view').handlers.change();
  await page.settle();
  assert.deepEqual(page.rendered, [[0, 255, 0, 255]], 'the MSX frame is drawn');
  held[0]();
  await page.settle();
  assert.deepEqual(page.rendered, [[0, 255, 0, 255]], 'the late DOS picture is not drawn');
});

test('default DOS frames keep updating and can switch machines while seat reads stay pending', async () => {
  let finishSeat;
  const page = fixture(request => request.url === '/api/v1/play/seat'
    ? new Promise(resolve => { finishSeat = () => resolve(response(seat)); }) : gameReply(request));
  await page.settle();
  assert.equal(page.rendered.length, 1, 'default DOS starts without a seat response');
  assert.equal(page.padButton.disabled, true, 'unread ownership does not authorize game inputs');
  await page.snapshotChanged();
  assert.equal(page.rendered.length, 2, 'a hung observer seat read does not hold the next frame');
  page.get('machine-view').value = 'msx';
  page.get('machine-view').handlers.change();
  await page.settle();
  assert.ok(page.requests.some(request => request.url.includes('msx_capture')));
  assert.equal(page.rendered.length, 3);
  finishSeat();
  await page.settle();
  assert.equal(page.rendered.length, 3, 'late initialization does not restart the selected view');
  await page.snapshotChanged();
  assert.equal(page.rendered.length, 4);
});

for (const [name, badScreen] of [
  ['raw rgb8 pixels', { format: 'rgb8', width: 1, height: 1, rgb_base64: '/wAA' }],
  ['a missing screen', undefined],
]) {
  test(`a frame rejected for ${name} is fetched again before acknowledging its mark`, async () => {
    let liveReads = 0;
    const page = fixture(({ url }) => {
      if (url === '/api/v1/play/seat') return response(seat);
      if (url === '/api/v1/play/pad') return response(layout);
      if (url === PARTICIPANTS_PATH) return response(roster);
      if (++liveReads === 1) return response({ ...frame, screen: badScreen });
      return response(url.includes('since=') ? { ...frame, state: 'unchanged' } : frame);
    });
    await page.settle();
    assert.equal(page.rendered.length, 0);
    await page.snapshotChanged();
    assert.deepEqual(page.rendered, [[255, 0, 0, 255]], 'same frame is eventually drawn');
    assert.equal(page.get('status').textContent, '');
    await page.snapshotChanged();
    const live = page.requests.filter(r => r.url.includes('/live?'));
    assert.equal(live[1].url.includes('since='), false, 'failed frame is not acknowledged');
    assert.equal(live[2].url.includes('since=3'), true, 'drawn frame is acknowledged');
  });
}

for (const [name, badPicture] of [
  ['a refused screen read', () => pictureResponse(RED, 503)],
  ['a picture that is not announced as image/png', () => ({ ok: true, status: 200,
    blob: async () => ({ parts: [Buffer.from(RED, 'base64')], type: 'application/json' }) })],
  ['bytes that are not a PNG', notPng],
  ['a dropped screen connection', () => { throw new Error('connection closed'); }],
]) {
  test(`a frame whose picture fails as ${name} is read again before acknowledging its mark`, async () => {
    let screenReads = 0;
    const page = fixture(gameReply, {
      screenReply: ({ url }) => ++screenReads === 1 ? badPicture() : pictureOf(url),
    });
    await page.settle();
    assert.equal(page.rendered.length, 0);
    assert.match(page.get('status').textContent, /화면을 읽지 못/);
    await page.snapshotChanged();
    assert.deepEqual(page.rendered, [[255, 0, 0, 255]], 'the next picture is drawn');
    await page.snapshotChanged();
    const live = page.requests.filter(r => r.url.includes('/live?'));
    assert.equal(live[1].url.includes('since='), false, 'failed frame is not acknowledged');
    assert.equal(live[2].url.includes('since=3'), true, 'drawn frame is acknowledged');
  });
}

test('the picture is read from the screen route with the invite, once per changed frame', async () => {
  const page = fixture(request => request.url.includes('since=')
    ? response({ ...frame, state: 'unchanged' }) : gameReply(request));
  await page.settle();
  assert.deepEqual(page.rendered, [[255, 0, 0, 255]]);
  assert.deepEqual(page.screenRequests.map(r => [r.url, r.authorization]),
    [[SCREEN_PATH + 'dos_capture', 'Bearer fixture-token']]);
  await page.snapshotChanged();
  assert.equal(page.screenRequests.length, 1, 'an unchanged frame reads no picture');
});

test('eject clears the last picture and the game pad', async () => {
  let ejected = false;
  const page = fixture(({ url }) => {
    if (url === '/api/v1/play/seat') return response(ejected
      ? seatOf({ machine: false, controller: null, saves_name: null }) : seat);
    if (url === '/api/v1/play/pad') return response(layout);
    return response(ejected
      ? { state: 'no_machine', activity: [{ at: 2, who: 'operator', action: 'eject' }] }
      : frame);
  });
  await page.settle();
  assert.equal(page.rendered.length, 1);
  ejected = true;
  await page.snapshotChanged();
  assert.equal(page.clears, 1);
  assert.equal(page.get('pad').hidden, true);
  assert.equal(page.padButton.disabled, true);
  assert.match(page.get('turn').textContent, /켜진 게임이 없/);
  assert.match(page.get('status').textContent, /켜진 게임이 없/);
});

test('no_machine hides the old pad while seat is unavailable and a loaded game restores controls', async () => {
  let ejected = false;
  const page = fixture(({ url }) => {
    if (url === '/api/v1/play/seat') return ejected ? response({}, 503) : response(seat);
    if (url === '/api/v1/play/pad') return response(layout);
    return response(ejected
      ? { state: 'no_machine', activity: [{ at: 2, who: 'operator', action: 'eject' }] }
      : frame);
  });
  await page.settle();
  ejected = true;
  await page.snapshotChanged();
  assert.equal(page.clears, 1);
  assert.equal(page.get('pad').hidden, true, 'no_machine is sufficient to hide the stale game pad');
  assert.equal(page.padButton.disabled, true);
  assert.equal(page.get('pass').disabled, true);
  assert.match(page.get('turn').textContent, /켜진 게임이 없/);
  assert.match(page.get('status').textContent, /자리 정보를 읽지 못/);
  ejected = false;
  await page.snapshotChanged();
  assert.equal(page.get('pad').hidden, false);
  assert.equal(page.padButton.disabled, false);
  assert.equal(page.get('pass').disabled, false);
  assert.match(page.get('turn').textContent, /내 차례/);
  assert.equal(page.get('status').textContent, '');
});

test('a malformed frame does not prevent new activity from refreshing the controller', async () => {
  let corrupt = false;
  const page = fixture(({ url }) => {
    if (url === '/api/v1/play/seat') return response(corrupt ? seatOf({ controller: 'operator' }) : seat);
    if (url === '/api/v1/play/pad') return response(layout);
    return response(corrupt ? { ...frame, change_count: 4,
      activity: [{ at: 2, who: 'minsu', action: 'pass operator' }] } : frame);
  }, { screenReply: ({ url }) => corrupt ? notPng() : pictureOf(url) });
  await page.settle();
  corrupt = true;
  await page.snapshotChanged();
  assert.match(page.get('turn').textContent, /operator.*차례/);
  assert.match(page.get('activity').children[0].textContent, /pass operator/);
  assert.match(page.get('status').textContent, /화면을 읽지 못/);
  assert.equal(page.rendered.length, 1);
});

test('healthy idle has no HTTP read timer and machine events do not scan seat authority', async () => {
  const page = fixture(gameReply); await page.settle();
  const before = page.allRequests.length;
  await page.settle(); assert.equal(page.allRequests.length, before);
  assert.equal(page.idleTimerCount, 0);
  const seatReads = () => page.requests.filter(r => r.url === '/api/v1/play/seat').length;
  const seatsBefore = seatReads();
  await page.machineChanged(300); await page.machineChanged(300);
  assert.equal(seatReads(), seatsBefore);
  await page.seatsChanged(); assert.equal(seatReads(), seatsBefore + 1);
  const stream = page.allRequests.find(r => r.url.startsWith('/api/v1/play/events?'));
  assert.equal(stream.authorization, 'Bearer fixture-token');
  assert.equal(stream.url.includes('fixture-token'), false);
});

test('the default spectator renders DOS before a stalled initial seat response', async () => {
  const page = fixture(request => request.url === '/api/v1/play/seat'
    ? new Promise(() => {}) : gameReply(request));
  await page.settle();
  assert.deepEqual(page.rendered[0], [255, 0, 0, 255]);
  assert.equal(page.padButton.disabled, true);
});

test('a failed read reconnects its observation and resynchronizes without a new input', async () => {
  let unavailable = false;
  const page = fixture(request => unavailable && request.url === '/api/v1/play/seat'
    ? response({}, 503) : gameReply(request));
  await page.settle(); unavailable = true; await page.seatsChanged();
  assert.equal(page.padButton.disabled, true);
  unavailable = false; await page.reconnect();
  assert.equal(page.padButton.disabled, false);
  assert.equal(page.requests.some(r => r.method === 'POST'), false);
  assert.equal(page.idleTimerCount, 0);
});

for (const heldPath of ['/api/v1/play/seat', '/api/v1/play/pad']) {
  test('retiring obsolete ' + heldPath + ' releases transport slots for later live frames', async () => {
    let incarnation = 1;
    let active = 0;
    let aborted = 0;
    let liveReads = 0;
    let seatReads = 0;
    const waiting = [];
    // A finite shared HTTP pool: unresolved old projections occupy the same
    // slots as live observations until their abort signal releases transport.
    const pump = () => {
      while (active < 2 && waiting.length > 0) waiting.shift()();
    };
    const page = fixture(request => new Promise((resolve, reject) => {
      const start = () => {
        active += 1;
        let finished = false;
        const finish = (result, error) => {
          if (finished) return;
          finished = true;
          active -= 1;
          if (error) reject(error); else resolve(result);
          pump();
        };
        if (request.signal) {
          const abort = () => { aborted += 1; finish(null, request.signal.reason); };
          if (request.signal.aborted) { abort(); return; }
          request.signal.addEventListener('abort', abort, { once: true });
        }
        if (request.url === '/api/v1/play/seat') seatReads += 1;
        const held = request.url === heldPath
          && (heldPath.endsWith('/pad') || seatReads >= 3);
        if (held) return;
        if (request.url === '/api/v1/play/seat') finish(response(seat));
        else if (request.url === '/api/v1/play/pad') finish(response(layout));
        else if (request.url === PARTICIPANTS_PATH) finish(response(roster));
        else {
          liveReads += 1;
          finish(response({ ...frame, incarnation: 'machine-' + incarnation }));
        }
      };
      waiting.push(start);
      pump();
    }));
    await page.settle();
    if (heldPath.endsWith('/seat')) await page.snapshotChanged();
    for (incarnation = 2; incarnation <= 5; incarnation += 1) {
      const before = liveReads;
      const next = page.machineChanged(300);
      await page.settle();
      assert.equal(liveReads, before + 1, 'replacement live frame is not queued behind obsolete reads');
      await next;
    }
    assert.ok(aborted >= 4, 'machine retirement releases each obsolete projection transport');
    assert.equal(waiting.length, 0);
    assert.equal(active, 1, 'only current projection remains pending');
    assert.equal(page.streamCount, 1);
  });
}

for (const stalePath of ['/api/v1/play/seat', '/api/v1/play/pad']) {
  test('an aborted ' + stalePath + ' response body cannot apply terminal authentication effects', async () => {
    const storage = new Map();
    let first = true;
    let releaseBody;
    let incarnation = 'machine-A';
    const body = new Promise(resolve => { releaseBody = resolve; });
    const page = fixture(({ url }) => {
      if (url === stalePath && first) {
        first = false;
        // Model a response body already delivered to a non-abort-aware
        // consumer: transport cancellation still fences its later effects.
        return { status: 401, json: () => body };
      }
      if (url === '/api/v1/play/seat') return response(seat);
      if (url === '/api/v1/play/pad') return response(layout);
      if (url === PARTICIPANTS_PATH) return response(roster);
      return response({ ...frame, incarnation });
    }, { storage });
    await page.settle();
    if (stalePath.endsWith('/pad')) {
      incarnation = 'machine-B';
      await page.machineChanged(300);
    }
    releaseBody({ auth_error_code: 'stale-token' });
    await page.settle();
    assert.equal(storage.get('masc.play.invite'), 'fixture-token', 'obsolete auth refusal cannot forget the active connection');
    assert.equal(page.streamCount, 1);
    assert.match(page.get('turn').textContent, /내 차례/);
    assert.equal(page.get('pad').hidden, false);
  });
}

for (const failure of ['http', 'schema', 'png']) {
  test(`a quiet ${failure} frame failure recovers through observation without input effects`, async () => {
    let bad = true;
    const page = fixture(request => {
      if (bad && request.url.startsWith('/api/v1/lane-addons/live')) {
        if (failure === 'http') return response({}, 409);
        if (failure === 'schema') return response({ state:'unexpected' });
      }
      return gameReply(request);
    }, { screenReply: ({ url }) => bad && failure === 'png' ? notPng() : pictureOf(url) });
    await page.settle();
    bad = false;
    await page.reconnect();
    assert.equal(page.rendered.at(-1)[0], 255);
    assert.equal(page.requests.some(request => request.method === 'POST'), false);
    assert.equal(page.idleTimerCount, 0);
  });
}

test('Play dispatches a room invalidation once across split CRLF and CR boundaries', async () => {
  const page = fixture(gameReply);
  await page.settle();
  const before = page.roomRequests.length;
  await page.sendChunk('event: play\r');
  await page.sendChunk('\ndata: {"change":\r');
  await page.sendChunk('data: "room"}\r');
  assert.equal(page.roomRequests.length, before);
  await page.sendChunk('\r');
  assert.equal(page.roomRequests.length, before + 1);
});

test('a Play response with the wrong media type closes and schedules reconnect', async () => {
  const page = fixture(gameReply, { streamType:'application/json' });
  await page.settle();
  assert.equal(page.streamCount, 0);
  assert.equal(page.idleTimerCount, 1);
});
