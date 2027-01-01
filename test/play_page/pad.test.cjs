// The pad a program declares.
const assert = require('node:assert/strict');
const test = require('node:test');
const {
  seatOf, seat, roster, PARTICIPANTS_PATH, frame, layout, response, gameReply, fixture, normalReply, stall,
} = require('./fixture.cjs');

for (const [reason, buttons] of [
  ['a repeated binding', [...layout.buttons, ...layout.buttons]],
  ['a missing key list', [{ ...layout.buttons[0], keys:null }]],
  ['no keys', [{ ...layout.buttons[0], keys:[] }]],
]) {
  test(`a pad with ${reason} cannot authorize a button press`, async () => {
    let fixed = false;
    const page = fixture(request => request.url === '/api/v1/play/pad'
      ? response(fixed ? layout : { ...layout, buttons }) : normalReply(request));
    await page.settle();
    page.padButton.handlers.click();
    await page.settle();
    assert.equal(page.requests.some(request => request.method === 'POST'), false);
    fixed = true;
    await page.reconnect();
    page.padButton.handlers.click();
    await page.settle();
    assert.deepEqual(page.requests.filter(r => r.method === 'POST').map(r => r.body),
      [{ button:'BTN_SOUTH', saves_name:'game', expected_revision:layout.revision }]);
  });
}

test('a changed binding in the same game drops the queue and reads the new layout before another press', async () => {
  const storage = new Map();
  const newer = { saves_name:layout.saves_name, revision:'b'.repeat(64),
    buttons:[{ ...layout.buttons[0], keys:['space'], label:'Jump' }] };
  const pressed = [];
  let active = layout;
  const page = fixture(request => {
    if (request.url !== '/api/v1/play/pad') return normalReply(request);
    if (request.method === 'GET') return response(active);
    pressed.push(request.body.expected_revision);
    if (request.body.expected_revision !== active.revision)
      return response({ code:'layout_changed', error:'layout changed' }, 409);
    return normalReply(request);
  }, { storage });
  await page.settle();
  active = newer;
  page.padButton.handlers.click();
  page.padButton.handlers.click();
  await page.settle();
  assert.deepEqual(pressed, [layout.revision]);
  assert.equal(storage.has('masc.play.pending'), false);
  assert.equal(page.padButton.textContent, 'Jump');
  assert.equal(page.padButton.title, 'space');
  page.padButton.handlers.click();
  await page.settle();
  assert.deepEqual(pressed, [layout.revision, newer.revision]);
  assert.equal(storage.has('masc.play.pending'), false);
});

test('a partial move under the displayed multi-key binding is terminal without replaying its suffix', async () => {
  const storage = new Map();
  const twoKeys = { ...layout, buttons:[{ ...layout.buttons[0], keys:['1', 'return'] }] };
  const page = fixture(request => request.url === '/api/v1/play/pad' && request.method === 'GET'
    ? response(twoKeys) : normalReply(request), { storage });
  await page.settle();
  page.padButton.handlers.click();
  page.padButton.handlers.click();
  await page.settle();
  assert.equal(page.requests.filter(request => request.method === 'POST').length, 1);
  assert.match(page.get('status').textContent, /일부만 입력/);
  assert.equal(storage.has('masc.play.pending'), false);
});

test('machine events progress frames while preserving an unsettled healthy pad read', async () => {
  let held;
  const page = fixture((request, signal) => {
    if (request.url === '/api/v1/play/pad') {
      held ??= signal;
      return new Promise(() => {});
    }
    return gameReply(request);
  });
  await page.settle(); const frames = page.rendered.length;
  await page.machineChanged(300);
  assert.equal(held.aborted, false);
  assert.ok(page.rendered.length > frames);
  assert.equal(page.requests.some(r => r.method === 'POST'), false);
});

test('an empty-activity frame retries a failed pad without requiring new seat activity', async () => {
  let padReads = 0;
  const page = fixture(request => {
    if (request.url === '/api/v1/play/pad') return ++padReads === 1 ? response({}, 503) : response(layout);
    if (request.url.includes('dos_capture')) return response({ ...frame, activity:[] });
    return gameReply(request);
  });
  await page.settle();
  assert.equal(padReads, 1);
  assert.equal(page.get('pad').hidden, true);
  await page.machineChanged(300);
  assert.equal(padReads, 2);
  assert.equal(page.get('pad').hidden, false);
});

test('a pad read retired by observation reconnection cannot apply its late layout', async () => {
  let finish, signal, reads = 0;
  const page = fixture((request, abort) => {
    if (request.url === '/api/v1/play/pad' && ++reads === 1) {
      signal = abort;
      return new Promise(resolve => { finish = () => resolve(response({ ...layout,
        saves_name:'stale-program' })); });
    }
    return gameReply(request);
  });
  await page.settle(); await page.breakObservation(); await page.reconnect();
  assert.equal(signal.aborted, true);
  finish(); await page.settle();
  page.padButton.handlers.click(); await page.settle();
  const input = page.requests.find(r => r.method === 'POST');
  assert.equal(input.body.saves_name, 'game');
});

test('changing spectator cancels its stalled pad without stopping the next view', async () => {
  let oldSignal;
  const page = fixture((request, signal) => {
    if (request.url === '/api/v1/play/pad') {
      oldSignal = signal;
      return new Promise(() => {});
    }
    return gameReply(request);
  });
  await page.settle();
  const frames = page.rendered.length;
  page.get('machine-view').value = 'msx';
  page.get('machine-view').handlers.change();
  await page.settle();
  assert.equal(oldSignal.aborted, true);
  assert.ok(page.rendered.length > frames);
});

test('a stalled pad layout read is replaced at the recovery cadence', async () => {
  let stalled;
  const page = fixture(request => {
    if (request.url === '/api/v1/play/pad' && stalled === undefined) {
      stalled = request;
      return new Promise(() => {});
    }
    return normalReply(request);
  });
  await page.settle();
  const padReads = () => page.requests.filter(r => r.url === '/api/v1/play/pad').length;
  assert.equal(padReads(), 1);
  assert.equal(page.get('pad').hidden, true, 'the pad waits for its layout');
  await page.breakObservation(); await page.reconnect();
  assert.equal(stalled.signal.aborted, true, 'the stalled read is retired');
  assert.equal(padReads(), 2, 'one replacement read');
  assert.equal(page.get('pad').hidden, false, 'the recovered layout shows the pad');
});

for (const replacement of ['no_machine then new program', 'new incarnation with the same program']) {
  test('an old pad response cannot restore controls after ' + replacement, async () => {
    let phase = 'A';
    let padReads = 0;
    let releaseOld;
    let oldRequest;
    const oldPad = new Promise(resolve => { releaseOld = resolve; });
    const newProgram = replacement === 'no_machine then new program' ? 'program-B' : seat.saves_name;
    const newLayout = { revision:'b'.repeat(64), saves_name: newProgram,
      buttons: [{ ...layout.buttons[0], label: 'new-layout' }] };
    const page = fixture(request => {
      const { url } = request;
      if (url === PARTICIPANTS_PATH) return response(roster);
      if (url === '/api/v1/play/seat') return response(seatOf({
        machine: phase !== 'empty', saves_name: phase === 'empty' ? null
          : phase === 'B' ? newProgram : seat.saves_name }));
      if (url === '/api/v1/play/pad') {
        if (++padReads === 1) { oldRequest = request; return oldPad; }
        return response(newLayout);
      }
      if (phase === 'empty') return response({ state: 'no_machine', activity: [] });
      return response({ ...frame, change_count: phase === 'B' ? 2 : 1,
        incarnation: phase === 'B' ? 'machine-B' : 'machine-A',
        activity: [{ at: phase === 'B' ? 2 : 1, who: 'operator', action: phase }] });
    });
    await page.settle();
    assert.equal(padReads, 1, 'old layout request is still held');
    if (replacement === 'no_machine then new program') {
      phase = 'empty';
      await page.machineChanged(300);
      assert.equal(page.get('pad').hidden, true, 'eject clears old controls while GET is pending');
    }
    phase = 'B';
    await page.machineChanged(300);
    assert.equal(padReads, 2, 'replacement layout can be read without waiting for obsolete GET');
    assert.equal(page.get('pad').hidden, false);
    assert.equal(page.padButton.textContent, 'new-layout');
    assert.equal(oldRequest.signal.aborted, true, 'retirement frees the obsolete HTTP request');
    releaseOld(replacement === 'no_machine then new program' ? response({}, 401) : response(layout));
    await page.settle();
    assert.equal(page.padButton.textContent, 'new-layout', 'late old layout cannot restore stale buttons');
    assert.equal(page.get('pad').hidden, false);
  });
}

test('a seat that reports a new program retires the stalled pad read before live does', async () => {
  let program = seat.saves_name;
  const pads = [];
  const newLayout = { revision:'b'.repeat(64), saves_name: 'program-B', buttons: [{ ...layout.buttons[0], label: 'new-layout' }] };
  const page = fixture(request => {
    if (request.url === '/api/v1/play/seat') return response(seatOf({ saves_name: program }));
    if (request.url === PARTICIPANTS_PATH) return response(roster);
    if (request.url === '/api/v1/play/pad') {
      pads.push(request);
      if (pads.length === 1) return stall(request.signal);
      return response(newLayout);
    }
    // Live keeps reporting incarnation A with unchanged activity.
    return response(frame);
  });
  await page.settle();
  assert.equal(pads.length, 1, 'program A layout read is stalled');
  program = 'program-B';
  await page.seatsChanged();
  assert.equal(pads[0].signal.aborted, true, 'the seat observation retires the program A layout read');
  assert.equal(pads.length, 2, 'the seat event reads the new program layout');
  assert.equal(page.padButton.textContent, 'new-layout');
});

test('a same-program incarnation replacement rereads a settled pad layout', async () => {
  let incarnation = 'machine-A', padReads = 0;
  const page = fixture(request => {
    if (request.url === '/api/v1/play/seat') return response(seat);
    if (request.url === PARTICIPANTS_PATH) return response(roster);
    if (request.url === '/api/v1/play/pad') {
      padReads += 1;
      return response(incarnation === 'machine-A' ? layout
        : { ...layout, buttons: [{ ...layout.buttons[0], label: 'new-layout' }] });
    }
    return response({ ...frame, incarnation });
  });
  await page.settle();
  assert.equal(page.padButton.textContent, layout.buttons[0].label, 'program A layout is settled');
  const settledReads = padReads;
  incarnation = 'machine-B';
  await page.machineChanged(300);
  await page.settle();
  assert.equal(padReads, settledReads + 1, 'the replacement machine rereads the same program layout');
  assert.equal(page.padButton.textContent, 'new-layout');
});

test('an incarnation replaced during a refused disconnect keeps stale controls closed', async () => {
  let incarnation = 'machine-A', releaseSession;
  const page = fixture(request => {
    if (request.url === '/api/v1/play/seat') return response(seat);
    if (request.url === '/api/v1/play/pad') return response(layout);
    if (request.url === PARTICIPANTS_PATH) return response(roster);
    if (request.method === 'POST') return normalReply(request);
    return response({ ...frame, incarnation });
  }, { sessionReply: () => new Promise(resolve => { releaseSession = resolve; }) });
  await page.settle();
  assert.equal(page.padButton.disabled, false, 'machine A authority admits input');
  const leaving = page.get('leave').handlers.click();
  await page.settle();
  incarnation = 'machine-B';
  await page.machineChanged(300);
  releaseSession(response({ ok: false, message: 'try later' }, 409));
  await leaving;
  await page.settle();
  assert.equal(page.padButton.disabled, true, 'machine A authority cannot return after the refusal');
  page.padButton.handlers.click();
  await page.settle();
  assert.equal(page.requests.some(r => r.method === 'POST' && r.url === '/api/v1/play/pad'), false);
});

test('a pad event observed on MSX cannot turn into a DOS move after changing view', async () => {
  const page = fixture(gameReply);
  await page.settle();
  page.get('machine-view').value = 'msx';
  page.get('machine-view').handlers.change();
  page.padButton.handlers.click();
  page.get('machine-view').value = 'dos';
  page.get('machine-view').handlers.change();
  await page.settle();
  assert.equal(page.requests.some(r => r.method === 'POST' && r.url === '/api/v1/play/pad'), false);
});

for (const status of [200,404]) test(`pad ${status} for an older program stays unsettled`, async () => {
  let held;
  const f=fixture(({url}) => {
    if(url==='/api/v1/play/seat') return response(seat);
    if(url==='/api/v1/play/pad') return new Promise(resolve => {held=resolve;});
    return gameReply({ url });
  });
  await f.settle();
  f.evaluate("seatSavesName='replacement'");
  held(response({saves_name:'game',buttons:[]},status));
  await f.settle();
  assert.equal(f.evaluate('padFor'),undefined);
  assert.equal(f.get('keys').hidden,true);
});

test('healthy slow layout completes across machine events without starvation', async () => {
  let finish, held, reads = 0;
  const page = fixture((request, signal) => {
    if (request.url === '/api/v1/play/pad') {
      reads++; held = signal;
      return new Promise(resolve => { finish = () => resolve(response(layout)); });
    }
    return gameReply(request);
  });
  await page.settle(); await page.machineChanged(300); await page.machineChanged(300);
  assert.equal(held.aborted, false);
  assert.equal(reads, 1);
  finish(); await page.settle();
  page.padButton.handlers.click(); await page.settle();
  assert.equal(page.requests.find(r => r.method === 'POST').body.saves_name, 'game');
});
