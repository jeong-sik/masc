// Keys and text sent to the game, and a write whose answer never came.
const assert = require('node:assert/strict');
const test = require('node:test');
const { activity, seatOf, seat, frame, layout, response, fixture, normalReply } = require('./fixture.cjs');

test('game input works on an HTTP origin without crypto.randomUUID', async () => {
  const storage = new Map();
  let acknowledge;
  const page = fixture(request => request.method === 'POST'
    ? new Promise(resolve => { acknowledge = () => resolve(normalReply(request)); })
    : normalReply(request), { storage });
  await page.settle();
  page.padButton.handlers.click();
  await page.settle();
  assert.equal(page.requests.filter(request => request.method === 'POST').length, 1);
  const marker = JSON.parse(storage.get('masc.play.pending'));
  assert.equal(marker.token, 'fixture-token');
  assert.match(marker.operation, /^[a-f0-9]{32}$/);
  acknowledge();
  await page.settle();
  assert.equal(storage.has('masc.play.pending'), false);
});

for (const [name, mutation] of [
  ['refused', () => response({ ok: false, error: 'not your turn' }, 409)],
  ['unknown', () => { throw new Error('connection lost after write'); }],
]) {
  test(`text is retained after a ${name} send outcome`, async () => {
    const page = fixture(request => request.method === 'POST' ? mutation() : normalReply(request));
    await page.settle();
    page.get('text').value = '123';
    page.get('send-text').handlers.click();
    await page.settle();
    assert.equal(page.get('text').value, '123');
    assert.equal(page.requests.filter(request => request.method === 'POST').length, 1);
  });
}

test('a pending text submission is sent once while a changed draft is retained', async () => {
  let complete;
  const page = fixture(request => request.method === 'POST'
    ? new Promise(resolve => { complete = resolve; }) : normalReply(request));
  await page.settle();
  page.get('text').value = '123';
  page.get('send-text').handlers.click();
  page.get('send-text').handlers.click();
  await page.settle();
  assert.equal(page.requests.filter(request => request.method === 'POST').length, 1);
  page.get('text').value = '456';
  complete(response({ ok:true, data:{ keys_pressed:3, unsaved:[] } }));
  await page.settle();
  assert.equal(page.get('text').value, '456');
  assert.equal(page.requests.filter(request => request.method === 'POST').length, 1);
});

test('a lost move response cannot forget a credential before the server acquires its seat', async () => {
  const storage = new Map();
  let holder = null;
  const reply = request => {
    if (request.url === '/api/v1/play/seat') return response(seatOf({ controller: holder }));
    if (request.method === 'POST') {
      assert.equal(JSON.parse(storage.get('masc.play.pending')).token, 'fixture-token', 'persist before dispatch');
      throw new Error('response lost while the server is still waiting for the lane');
    }
    return normalReply(request);
  };
  const page = fixture(reply, { storage });
  await page.settle();
  page.get('text').value = '123';
  page.get('send-text').handlers.click();
  await page.settle();
  await page.get('leave').handlers.click();
  assert.equal(storage.get('masc.play.invite'), 'fixture-token');
  assert.equal(JSON.parse(storage.get('masc.play.pending')).token, 'fixture-token');
  assert.equal(page.get('text').value, '123');
  page.padButton.handlers.click();
  await page.settle();
  assert.equal(page.requests.filter(r => r.method === 'POST').length, 1);

  // Even a free seat on reload is not a receipt for the delayed request.
  const recovered = fixture(reply, { storage, hash: '#new-token' });
  await recovered.settle();
  await recovered.get('leave').handlers.click();
  assert.equal(recovered.requests.some(r => r.method === 'POST'), false);
  assert.ok(recovered.requests.every(r => r.authorization === 'Bearer fixture-token'));
  assert.equal(JSON.parse(storage.get('masc.play.pending')).token, 'fixture-token');
  holder = 'minsu';
  await recovered.snapshotChanged();
  assert.equal(recovered.padButton.disabled, true);
  assert.equal(storage.get('masc.play.invite'), 'fixture-token', 'retain the late controller identity');
  assert.match(recovered.get('status').textContent, /운영자에게 초대 회수/);
});

test('reload during an unresolved fetch retains the outstanding operation', async () => {
  const storage = new Map();
  const page = fixture(request => request.method === 'POST' ? new Promise(() => {}) : normalReply(request), { storage });
  await page.settle();
  page.padButton.handlers.click();
  await page.settle();
  const reloaded = fixture(normalReply, { storage, hash: '' });
  await reloaded.settle();
  await reloaded.get('leave').handlers.click();
  assert.equal(reloaded.requests.some(r => r.method === 'POST'), false);
  assert.equal(JSON.parse(storage.get('masc.play.pending')).token, 'fixture-token');
});

for (const status of [401, 403, 503]) {
  test(`HTTP ${status} on a later read cannot settle an earlier lost write`, async () => {
    const storage = new Map([
      ['masc.play.invite', 'fixture-token'], ['masc.play.pending', JSON.stringify({ token: 'fixture-token', operation: 'previous' })],
    ]);
    const page = fixture(() => response({ auth_error_code: 'invalid_token', error: 'unavailable' }, status), { storage, hash: '' });
    await page.settle();
    await page.get('leave').handlers.click();
    assert.equal(storage.get('masc.play.invite'), 'fixture-token');
    assert.equal(JSON.parse(storage.get('masc.play.pending')).token, 'fixture-token');
    assert.equal(page.requests.some(r => r.method === 'POST'), false);
  });
}

test('unavailable tab storage prevents dispatch instead of losing reload recovery', async () => {
  const storage = new Map();
  const page = fixture(normalReply, { storage });
  await page.settle();
  storage.set = () => { throw new Error('storage denied'); };
  page.padButton.handlers.click();
  await page.settle();
  assert.equal(page.requests.some(r => r.method === 'POST'), false);
  assert.match(page.get('status').textContent, /입력을 보내지 않았/);
});

for (const [name, reply] of [
  ['success', response({ ok:true, revision:layout.revision, data:{ keys_pressed:1, saves_name:'game', unsaved:[] } })],
  ['worker refused before input', response({ ok:false, effect_disposition:'proven_pre_effect' }, 400)],
  ['worker unavailable before input', response({ ok:false, effect_disposition:'proven_pre_effect' }, 503)],
  ['DOS refusal', response({ ok: false, message: 'not your turn' }, 409)],
  ['pad refusal', response({ code: 'program_changed', error: 'game changed' }, 409)],
  ['warm-up refusal', response({ error: 'not initialized', code: 'not_initialized' }, 503)],
]) {
  test(`an acknowledged ${name} clears its own marker before a failing seat read`, async () => {
    const storage = new Map();
    let sent = false;
    const page = fixture(request => {
      if (request.method === 'POST') { sent = true; return reply; }
      if (sent && request.url === '/api/v1/play/seat') throw new Error('seat unavailable');
      return normalReply(request);
    }, { storage });
    await page.settle();
    page.padButton.handlers.click();
    await page.settle();
    assert.equal(storage.has('masc.play.pending'), false);
    assert.equal(storage.get('masc.play.invite'), 'fixture-token');
    assert.doesNotMatch(page.get('status').textContent, /운영자에게 초대 회수/);
  });
}

test('a refused write ends its bearer even when its acknowledgement cannot read storage', async () => {
  const storage = new Map();
  let refused = false;
  const page = fixture(request => {
    if (request.method === 'POST') { refused = true; return response({ auth_error_code: 'invalid_token', error: 'revoked' }, 401); }
    return refused ? response({}, 401) : normalReply(request);
  }, { storage });
  await page.settle();
  const read = storage.get.bind(storage);
  storage.get = key => { if (refused) throw new Error('storage denied'); return read(key); };
  page.padButton.handlers.click();
  await page.settle();
  const before = page.requests.length;
  await page.snapshotChanged();
  assert.equal(page.requests.length, before, 'the rejected bearer stops polling');
  assert.notEqual(read('masc.play.pending'), undefined, 'unreadable pending evidence is kept');
});

for (const [name, reply] of [
  ['reported unknown', response({ ok:false, effect_disposition:'effect_outcome_unknown', message:'no answer' }, 503)],
  ['fault after input', response({ ok:false, effect_disposition:'proven_post_effect' }, 400)],
  ['unqualified worker failure', response({ ok:false, message:'busy' }, 503)],
  ['timeout', response({ ok:false, error:'timeout', code:'timeout' }, 408)],
  ['not final', response({ ok:true, revision:layout.revision, data:{ keys_pressed:1, saves_name:'game', unsaved:[] } }, 202)],
  ['contradictory', response({ ok:true, error:'busy', data:{ keys_pressed:1, saves_name:'game' } })],
  ['stale layout', response({ ok:true, revision:'b'.repeat(64), data:{ keys_pressed:1, saves_name:'game', unsaved:[] } })],
  ['bare success', response({ ok:true })],
  ['another program', response({ ok:true, revision:layout.revision, data:{ keys_pressed:1, saves_name:'other' } })],
  ['more keys than bound', response({ ok:true, revision:layout.revision, data:{ keys_pressed:2, saves_name:'game' } })],
]) {
  test(`an uncertain pad reply (${name}) keeps the marker and blocks the next move even on reload`, async () => {
    const storage = new Map();
    const page = fixture(request => request.method === 'POST' ? reply : normalReply(request), { storage });
    await page.settle();
    page.padButton.handlers.click();
    page.padButton.handlers.click();
    await page.settle();
    const pending = storage.get('masc.play.pending');
    assert.ok(pending);
    assert.equal(page.requests.filter(r => r.method === 'POST').length, 1);
    await page.get('leave').handlers.click();
    assert.equal(storage.get('masc.play.pending'), pending);
    assert.equal(storage.get('masc.play.invite'), 'fixture-token');
    const next = fixture(normalReply, { storage, hash:'' });
    await next.settle();
    next.padButton.handlers.click();
    await next.settle();
    assert.equal(next.requests.some(r => r.method === 'POST'), false);
    assert.equal(storage.get('masc.play.pending'), pending);
  });
}

test('a handoff to a different controller does not settle the requested pass', async () => {
  const storage = new Map();
  const page = fixture(request => request.method === 'POST'
    ? response({ ok:true, data:{ controller:null } }) : normalReply(request), { storage });
  await page.settle();
  page.get('pass-to').value = 'operator';
  page.get('pass').handlers.click();
  await page.settle();
  assert.ok(storage.has('masc.play.pending'));
  assert.equal(page.padButton.disabled, true);
});

test('a save failure after a partial text write names both outcomes and suppresses queued moves', async () => {
  const storage = new Map();
  const page = fixture(request => request.method === 'POST'
    ? response({ ok:true, data:{ keys_pressed:1, unsaved:['SAVE.DAT'] } }) : normalReply(request), { storage });
  await page.settle();
  page.get('text').value = '123';
  page.get('send-text').handlers.click();
  page.padButton.handlers.click();
  await page.settle();
  assert.equal(page.get('text').value, '23');
  assert.match(page.get('status').textContent, /일부만 입력.*저장에 실패/);
  assert.equal(page.requests.filter(r => r.method === 'POST').length, 1);
  assert.equal(storage.has('masc.play.pending'), false);
  await page.get('leave').handlers.click();
  assert.equal(storage.size, 0);
});

test('a malformed mutation response remains unknown rather than enabling a retry', async () => {
  const storage = new Map();
  const page = fixture(request => request.method === 'POST' ? response({}, 502) : normalReply(request), { storage });
  await page.settle();
  page.padButton.handlers.click();
  await page.settle();
  await page.get('leave').handlers.click();
  assert.equal(JSON.parse(storage.get('masc.play.pending')).token, 'fixture-token');
  assert.equal(page.requests.filter(r => r.method === 'POST').length, 1);
});

for (const action of ['disconnect', 'input', 'auth failure']) {
  test(`a restored older document cannot clear a newer unknown write via ${action}`, async () => {
    const storage = new Map();
    let authFails = false;
    const reply = request => authFails ? response({}, 401)
      : request.url === '/api/v1/play/seat' ? response(seatOf({ controller: null })) : normalReply(request);
    const cached = fixture(reply, { storage });
    await cached.settle();
    const newer = fixture(request => request.method === 'POST'
      ? Promise.reject(new Error('lost response')) : reply(request), { storage, hash: '' });
    await newer.settle();
    newer.padButton.handlers.click();
    await newer.settle();
    const marker = storage.get('masc.play.pending');
    cached.restoreFromCache();
    assert.equal(cached.reloads, 1, 'bfcache restoration reloads its identity');
    // Boundary guards also work before the requested reload has completed.
    if (action === 'disconnect') await cached.get('leave').handlers.click();
    else if (action === 'input') { cached.padButton.handlers.click(); await cached.settle(); }
    else { authFails = true; await cached.snapshotChanged(); }
    assert.equal(cached.requests.some(r => r.method === 'POST'), false);
    assert.equal(storage.get('masc.play.pending'), marker);
    assert.equal(storage.get('masc.play.invite'), 'fixture-token');
  });
}

test('an old acknowledgement cannot remove a different operation marker', async () => {
  const storage = new Map();
  let acknowledge;
  const page = fixture(request => request.method === 'POST'
    ? new Promise(resolve => { acknowledge = () => resolve(normalReply(request)); }) : normalReply(request), { storage });
  await page.settle();
  page.padButton.handlers.click();
  await page.settle();
  const replacement = JSON.stringify({ token: 'fixture-token', operation: 'different-operation' });
  storage.set('masc.play.pending', replacement);
  acknowledge();
  await page.settle();
  assert.equal(storage.get('masc.play.pending'), replacement);
  await page.get('leave').handlers.click();
  assert.equal(storage.get('masc.play.invite'), 'fixture-token');
  assert.equal(page.requests.filter(r => r.method === 'POST').length, 1);
});

test('a plain-text 413 settles the rejected input without losing its draft', async () => {
  const storage = new Map();
  const page = fixture(request => request.method === 'POST'
    ? { status:413, json:async () => { throw new SyntaxError('plain text'); } }
    : normalReply(request), { storage });
  await page.settle();
  page.get('text').value = 'too large';
  page.get('send-text').handlers.click();
  await page.settle();
  assert.equal(page.get('text').value, 'too large');
  assert.equal(storage.has('masc.play.pending'), false);
  assert.equal(page.padButton.disabled, false);
  assert.match(page.get('status').textContent, /413/);
  await page.get('leave').handlers.click();
  assert.equal(storage.size, 0, 'a refused input does not block departure');
});

for (const [count, remaining] of [[0, '123'], [1, '23'], [3, '']]) {
  test(`a DOS text receipt for ${count} keys retains exactly the unpressed suffix`, async () => {
    const page = fixture(request => request.url === '/api/v1/dos/type'
      ? response({ ok:true, data:{ keys_pressed:count } }) : normalReply(request));
    await page.settle();
    page.get('text').value = '123';
    page.get('send-text').handlers.click();
    await page.settle();
    assert.equal(page.get('text').value, remaining);
    assert.equal(page.requests.filter(request => request.method === 'POST').length, 1, 'no automatic suffix replay');
    if (remaining) assert.match(page.get('status').textContent, /일부만 입력/);
  });
}

test('a partial text receipt preserves a draft edited while the request ran', async () => {
  let finish;
  const page = fixture(request => request.url === '/api/v1/dos/type'
    ? new Promise(resolve => { finish = () => resolve(response({ ok:true, data:{ keys_pressed:1 } })); }) : normalReply(request));
  await page.settle();
  page.get('text').value = '123';
  page.get('send-text').handlers.click();
  await page.settle();
  page.get('text').value = '456';
  finish();
  await page.settle();
  assert.equal(page.get('text').value, '456');
});

for (const count of [undefined, -1, 4, 0.5]) {
  test(`an invalid text count ${count} keeps the entire draft with an explanation`, async () => {
    const page = fixture(request => request.url === '/api/v1/dos/type'
      ? response({ ok:true, data:{ keys_pressed:count } }) : normalReply(request));
    await page.settle();
    page.get('text').value = '123';
    page.get('send-text').handlers.click();
    await page.settle();
    assert.equal(page.get('text').value, '123');
    assert.match(page.get('status').textContent, /글자 수를 확인하지 못/);
    assert.equal(page.get('send-text').disabled, true);
  });
}

for (const [count, remaining] of [[1, '가x'], [3, 'x']]) {
  test(`a ${count}-byte text acknowledgement preserves Unicode boundaries`, async () => {
    const page = fixture(request => request.url === '/api/v1/dos/type'
      ? response({ ok:true, data:{ keys_pressed:count } }) : normalReply(request));
    await page.settle();
    page.get('text').value = '가x';
    page.get('send-text').handlers.click();
    await page.settle();
    assert.equal(page.get('text').value, remaining);
    if (count === 1) assert.match(page.get('status').textContent, /글자 중간/);
  });
}

test('a pre-dispatch 429 preserves the draft and allows a later retry', async () => {
  const storage = new Map();
  let attempts = 0;
  const page = fixture(request => request.url === '/api/v1/dos/type'
    ? ++attempts === 1 ? response({ error:'Too Many Requests', message:'Try later' }, 429)
      : response({ ok:true, data:{ keys_pressed:3 } })
    : normalReply(request), { storage });
  await page.settle();
  page.get('text').value = '123';
  page.get('send-text').handlers.click();
  await page.settle();
  assert.equal(storage.has('masc.play.pending'), false);
  assert.equal(page.get('text').value, '123');
  assert.equal(page.padButton.disabled, false);
  page.get('send-text').handlers.click();
  await page.settle();
  assert.equal(page.get('text').value, '');
  assert.equal(attempts, 2);
  await page.get('leave').handlers.click();
  assert.equal(storage.size, 0);
});

for (const [name, receipt, remaining] of [
  ['successful', response({ ok:true, data:{ keys_pressed:1 } }), '23'],
  ['refused', response({ ok:false, message:'try later' }, 409), '123'],
]) {
  test(`disconnect drains a ${name} write without waiting for its stalled seat projection`, async () => {
    const storage = new Map();
    let afterWrite = false, finishProjection;
    const page = fixture(request => {
      if (request.url === '/api/v1/dos/type') { afterWrite = true; return receipt; }
      if (afterWrite && request.url === '/api/v1/play/seat')
        return new Promise(resolve => { finishProjection = resolve; });
      return normalReply(request);
    }, { storage });
    await page.settle();
    page.get('text').value = '123';
    page.get('send-text').handlers.click();
    await page.settle();
    assert.equal(typeof finishProjection, 'function', 'post-write read really is pending');
    assert.equal(storage.has('masc.play.pending'), false, 'write has a terminal receipt');
    assert.equal(page.get('text').value, remaining, 'the text receipt does not wait for projection');
    let disconnected = false;
    page.get('leave').handlers.click().then(() => { disconnected = true; });
    await page.settle();
    assert.equal(disconnected, true, 'no read response is needed to finish departure');
    assert.equal(storage.size, 0);
    assert.deepEqual(page.requests.filter(request => request.method === 'POST').map(request => request.url),
      ['/api/v1/dos/type', '/api/v1/play/session']);
    finishProjection(response(seat));
    await page.settle();
    assert.match(page.get('turn').textContent, /연결을 끊었/);
    assert.equal(page.padButton.disabled, true, 'late projection cannot revive ended controls');
    assert.equal(storage.size, 0);
  });
}

test('live activity from a queued input does not drop the next queued key', async () => {
  let holdSeat = false, liveActivity = activity, finishFirst;
  const page = fixture(request => {
    if (request.url === '/api/v1/play/seat') return holdSeat ? new Promise(() => {}) : response(seat);
    if (request.method === 'POST' && request.url === '/api/v1/play/pad' && finishFirst === undefined)
      return new Promise(resolve => { finishFirst = () => resolve(normalReply(request)); });
    if (request.url.startsWith('/api/v1/lane-addons/live')) return response({ ...frame, activity: liveActivity });
    return normalReply(request);
  });
  await page.settle();
  const presses = () => page.requests.filter(r => r.method === 'POST' && r.url === '/api/v1/play/pad').length;
  page.padButton.handlers.click();
  page.padButton.handlers.click();
  await page.settle();
  assert.equal(presses(), 1, 'input is serialized');
  // The first press is visible in the live feed before the second is sent.
  holdSeat = true;
  liveActivity = [{ at: 2, who: 'minsu', action: 'pad BTN_SOUTH' }, ...activity];
  const seatReads = page.requests.filter(r => r.url === '/api/v1/play/seat').length;
  await page.machineChanged(300);
  assert.equal(page.requests.filter(r => r.url === '/api/v1/play/seat').length, seatReads,
    'the authority read waits for the queue');
  finishFirst();
  await page.settle();
  assert.equal(presses(), 2, 'the queued key is sent');
  assert.equal(page.requests.filter(r => r.url === '/api/v1/play/seat').length, seatReads + 1,
    'one authority read follows the drained queue');
});

test('two queued distinct keys survive the first write while its projection read can stall', async () => {
  let completeFirst, holdProjection = false;
  const presses = [];
  const page = fixture(request => {
    if (request.url === '/api/v1/play/seat' && holdProjection) return new Promise(() => {});
    if (request.method === 'POST' && request.url === '/api/v1/dos/press') {
      presses.push(request.body.keys[0]);
      if (presses.length === 1) return new Promise(resolve => {
        completeFirst = () => { holdProjection = true; resolve(normalReply(request)); };
      });
      return normalReply(request);
    }
    return normalReply(request);
  });
  await page.settle();
  const keydown = page.get('screen-wrap').handlers.keydown;
  keydown({ key:'a', preventDefault() {} });
  keydown({ key:'b', preventDefault() {} });
  await page.settle();
  assert.deepEqual(presses, ['a'], 'the writes remain serialized');
  completeFirst();
  await page.settle();
  assert.deepEqual(presses, ['a', 'b'], 'the projection read does not drop already-queued input');
  await page.get('leave').handlers.click();
  assert.equal(page.requests.at(-1).url, '/api/v1/play/session', 'disconnect does not wait for projection');
});

test('a key typed through the Korean input method is named by where it sits', async () => {
  const presses = [];
  const page = fixture(request => {
    if (request.method === 'POST' && request.url === '/api/v1/dos/press') {
      presses.push(request.body.keys[0]);
      return normalReply(request);
    }
    return normalReply(request);
  });
  await page.settle();
  const keydown = page.get('screen-wrap').handlers.keydown;
  const prevented = [];
  const down = event => keydown({ ...event, preventDefault() { prevented.push(event.key + '/' + event.code); } });
  down({ key:'ㅛ', code:'KeyY' });
  down({ key:'Process', code:'KeyY', shiftKey:true });
  down({ key:'Process', code:'Enter' });
  down({ key:'Process', code:'Space' });
  down({ key:'ㄱ', code:'Digit1', shiftKey:true });
  down({ key:'é', code:'Digit2' });
  down({ key:'a', code:'KeyA', ctrlKey:true });
  down({ key:'Process', code:'Digit7' });
  await page.settle();
  assert.deepEqual(presses, ['y', 'Y', 'return', 'space', '7'],
    'jamo and Process keys go as the US key at that place; a shifted digit, a layout character and Ctrl do not go');
  assert.deepEqual(prevented, ['ㅛ/KeyY', 'Process/KeyY', 'Process/Enter', 'Process/Space', 'Process/Digit7'],
    'only a key that is sent is taken from the browser');
});

for (const [name, reply] of [
  ['success', response({ ok:true, revision:layout.revision, data:{ keys_pressed:1, saves_name:'game', unsaved:[] } })],
  ['refusal', response({ ok: false, message: 'not your turn' }, 409)],
]) {
  test(`a read rejected during an admitted ${name} ends the page once the write settles`, async () => {
    const storage = new Map();
    let acknowledge, rejected = false;
    const page = fixture(request => {
      if (request.method === 'POST') return new Promise(resolve => { acknowledge = () => resolve(reply); });
      return rejected ? response({}, 401) : normalReply(request);
    }, { storage });
    await page.settle();
    page.padButton.handlers.click();
    await page.settle();
    rejected = true;
    await page.snapshotChanged();
    assert.equal(page.evaluate('authRejected'), true);
    assert.equal(storage.get('masc.play.invite'), 'fixture-token', 'the admitted write keeps its bearer while unsettled');
    acknowledge();
    await page.settle();
    assert.equal(storage.has('masc.play.pending'), false);
    assert.equal(storage.has('masc.play.invite'), false, 'the rejected bearer is removed after the write settles');
    assert.equal(page.evaluate('ended'), true);
  });
}
