// The invitation: joining, leaving, coming back, and an invitation that ended.
const assert = require('node:assert/strict');
const test = require('node:test');
const {
  activity, seatOf, seat, frame, layout, response, emptyRoom, gameReply, fixture, normalReply,
} = require('./fixture.cjs');

test('public-room failure does not prevent controller release and disconnect', async () => {
  const storage = new Map();
  let released = false;
  const page = fixture(gameReply, { storage,
    sessionReply: ({ body }) => { released = !body.connected; return response({ ok:true, connected:body.connected }); },
    roomReply: () => { throw new Error('room unavailable'); } });
  await page.settle();
  await page.get('leave').handlers.click();
  await page.settle();
  assert.equal(released, true);
  assert.equal(storage.get('masc.play.invite'), undefined);
});

test('a silent room leave cannot hold disconnect after controller release', async () => {
  const storage = new Map();
  let release;
  const page = fixture(gameReply, {
    storage,
    sessionReply: () => new Promise(resolve => { release = () => resolve(response({ ok:true, connected:false })); }),
    roomReply: ({ body }) => body.action === 'leave'
      ? new Promise(() => {}) : response(emptyRoom),
  });
  await page.settle();
  let completed = false;
  const disconnected = page.get('leave').handlers.click().then(() => { completed = true; });
  await page.settle();
  assert.equal(storage.get('masc.play.invite'), 'fixture-token');
  assert.equal(completed, false, 'controller release still needs an acknowledgment');
  assert.equal(page.roomRequests.some(request => request.body.action === 'leave'), false);
  release();
  await page.settle();
  const leaves = page.roomRequests.filter(request => request.body.action === 'leave');
  assert.equal(leaves.length, 1);
  assert.equal(leaves[0].authorization, 'Bearer fixture-token');
  assert.equal(completed, true, 'presence cleanup must not hold local disconnect');
  await disconnected;
  assert.equal(storage.get('masc.play.invite'), undefined);
  assert.match(page.get('turn').textContent, /연결을 끊었/);
  page.navigateFragment('#fixture-token');
  assert.equal(page.reloads, 1, 'the disconnected tab can reopen its original invitation');
});

test('revoked access keeps controls disabled and stops sending moves', async () => {
  let revoked = false;
  const page = fixture(({ url }) => {
    if (revoked) return response({}, 401);
    if (url === '/api/v1/play/seat') return response(seat);
    if (url === '/api/v1/play/pad') return response(layout);
    return gameReply({ url });
  });
  await page.settle();
  assert.equal(page.padButton.disabled, false);
  revoked = true;
  await page.snapshotChanged();
  assert.equal(page.padButton.disabled, true);
  assert.equal(page.get('pass').disabled, true);
  assert.match(page.get('turn').textContent, /초대가 끝났거나 회수/);
  page.padButton.handlers.click();
  page.get('pass-to').handlers.focus?.();
  await page.settle();
  assert.equal(page.requests.some(request => request.method === 'POST'), false);
});

test('reloading reconnects the same tab and disconnect clears its credential', async () => {
  const storage = new Map();
  const first = fixture(normalReply, { storage });
  await first.settle();
  const reloaded = fixture(normalReply, { storage, hash: '' });
  await reloaded.settle();
  assert.match(reloaded.get('turn').textContent, /내 차례/);
  assert.ok(reloaded.requests.every(request => request.authorization === 'Bearer fixture-token'));
  await reloaded.get('leave').handlers.click();
  const left = fixture(normalReply, { storage, hash: '' });
  await left.settle();
  assert.equal(left.requests.length, 0);
  assert.equal(storage.size, 0);
});

test('a revoked invitation clears the tab credential and a new link replaces it', async () => {
  const storage = new Map([['masc.play.invite', 'old-token']]);
  const revoked = fixture(() => response({}, 401), { storage, hash: '' });
  await revoked.settle();
  assert.equal(storage.size, 0);
  const fresh = fixture(normalReply, { storage, hash: '#new-token' });
  await fresh.settle();
  assert.ok(fresh.requests.every(request => request.authorization === 'Bearer new-token'));
});

test('disconnect releases its own controller before forgetting the credential', async () => {
  const storage = new Map();
  let release;
  const page = fixture(normalReply, { storage, sessionReply: () =>
    new Promise(resolve => { release = () => resolve(response({ ok:true, connected:false })); }) });
  await page.settle();
  const disconnected = page.get('leave').handlers.click();
  await page.settle();
  assert.equal(page.get('leave').disabled, true);
  assert.equal(storage.get('masc.play.invite'), 'fixture-token');
  assert.deepEqual(page.requests.filter(request => request.method === 'POST'), [{
    url: '/api/v1/play/session', authorization: 'Bearer fixture-token', method: 'POST', body: { connected:false },
  }]);
  release();
  await disconnected;
  assert.equal(storage.size, 0);
  assert.match(page.get('turn').textContent, /연결을 끊었/);
});

test('a spectator disconnects without releasing another participant', async () => {
  const storage = new Map();
  const page = fixture(request => request.url === '/api/v1/play/seat'
    ? response(seatOf({ controller: 'operator' })) : normalReply(request), { storage });
  await page.settle();
  await page.get('leave').handlers.click();
  assert.deepEqual(page.requests.filter(request => request.method === 'POST').map(request => request.body), [{ connected:false }]);
  assert.equal(storage.size, 0);
});

for (const [name, release] of [
  ['refused', () => response({ ok: false }, 409)],
  ['unknown', () => { throw new Error('connection lost after release'); }],
]) {
  test(`a ${name} disconnect retains its credential across reload for recovery`, async () => {
    const storage = new Map();
    const page = fixture(normalReply, { storage, sessionReply:release });
    await page.settle();
    await page.get('leave').handlers.click();
    assert.equal(storage.get('masc.play.invite'), 'fixture-token');
    assert.match(page.get('status').textContent, /초대 연결을 유지/);
    assert.equal(page.get('leave').disabled, false, 'disconnect can be retried');
    const recovered = fixture(request => request.url === '/api/v1/play/seat'
      ? response(seatOf({ controller: null })) : normalReply(request), { storage, hash: '' });
    await recovered.settle();
    assert.ok(recovered.requests.every(request => request.authorization === 'Bearer fixture-token'));
    await recovered.get('leave').handlers.click();
    assert.equal(recovered.requests.some(request => request.method === 'POST'), name !== 'unknown');
    assert.deepEqual([...storage.keys()].sort(), name === 'unknown'
      ? ['masc.play.departure', 'masc.play.document', 'masc.play.invite', 'masc.play.pending', 'masc.play.room.clients'] : []);
    if (name === 'unknown') {
      assert.match(recovered.get('status').textContent, /운영자에게 초대 회수/);
      assert.equal(recovered.padButton.disabled, true);
    }
  });
}

test('disconnect relies on the atomic server transition even when seat reads fail', async () => {
  const storage = new Map();
  let failSeat = false;
  const page = fixture(request => failSeat && request.url === '/api/v1/play/seat'
    ? response({}, 503) : normalReply(request), { storage });
  await page.settle();
  failSeat = true;
  await page.get('leave').handlers.click();
  assert.equal(storage.get('masc.play.invite'), undefined);
  assert.deepEqual(page.requests.filter(request => request.method === 'POST').map(request => request.body), [{ connected:false }]);
  assert.equal(page.padButton.disabled, true);
});

test('disconnect drains an admitted move that acquires control and suppresses queued input', async () => {
  const storage = new Map();
  let holder = null, finishMove, finishRelease;
  const page = fixture(request => {
    if (request.url === '/api/v1/play/seat') return response(seatOf({ controller: holder }));
    if (request.method === 'POST' && request.url === '/api/v1/dos/type') {
      return new Promise(resolve => { finishMove = () => { holder = 'minsu'; resolve(normalReply(request)); }; });
    }
    return normalReply(request);
  }, { storage, sessionReply: () => new Promise(resolve => {
    finishRelease = () => { holder = null; resolve(response({ ok:true, connected:false })); };
  }) });
  await page.settle();
  page.get('text').value = '123';
  page.get('send-text').handlers.click();
  await page.settle();
  page.padButton.handlers.click();
  const disconnected = page.get('leave').handlers.click();
  page.padButton.handlers.click();
  await page.snapshotChanged();
  assert.equal(page.padButton.disabled, true, 'a concurrent seat poll cannot reenable input during disconnect');
  assert.equal(storage.get('masc.play.invite'), 'fixture-token');
  assert.equal(page.requests.filter(request => request.method === 'POST').length, 1);
  finishMove();
  await page.settle();
  assert.deepEqual(page.requests.filter(request => request.method === 'POST').map(request => request.url),
    ['/api/v1/dos/type', '/api/v1/play/session']);
  assert.equal(storage.get('masc.play.invite'), 'fixture-token');
  finishRelease();
  await disconnected;
  assert.equal(holder, null);
  assert.equal(storage.size, 0);
});

test('a stale live response cannot bypass the atomic disconnect transition', async () => {
  const storage = new Map();
  let defer = false, completeDisconnect, completeLive;
  const page = fixture(request => {
    if (defer && request.url.startsWith('/api/v1/lane-addons/live')) {
      return new Promise(resolve => { completeLive = resolve; });
    }
    return normalReply(request);
  }, { storage, sessionReply: () => new Promise(resolve => { completeDisconnect = resolve; }) });
  await page.settle();
  defer = true;
  const poll = page.snapshotChanged();
  const disconnected = page.get('leave').handlers.click();
  await page.settle();
  // A stale projection cannot turn the explicit disconnect into local-only cleanup.
  defer = false;
  completeDisconnect(response({ ok:true, connected:false }));
  completeLive(response({ state: 'no_machine', activity }));
  await Promise.all([poll, disconnected]);
  assert.deepEqual(page.requests.filter(request => request.method === 'POST').map(request => ({
    url: request.url, body: request.body,
  })), [{ url: '/api/v1/play/session', body: { connected:false } }]);
  assert.equal(storage.size, 0);
});

test('reopening the invitation in a disconnected tab reloads authentication', async () => {
  const storage = new Map();
  const page = fixture(normalReply, { storage });
  await page.settle();
  await page.get('leave').handlers.click();
  assert.equal(storage.size, 0);
  page.navigateFragment('#fixture-token');
  assert.equal(page.reloads, 1);
  const reopened = fixture(normalReply, { storage, hash: '#fixture-token' });
  await reopened.settle();
  assert.match(reopened.get('turn').textContent, /내 차례/);
  assert.ok(reopened.requests.every(request => request.authorization === 'Bearer fixture-token'));
});

test('a different invitation requires disconnecting the current holder first', async () => {
  const storage = new Map();
  const page = fixture(normalReply, { storage });
  await page.settle();
  page.navigateFragment('');
  assert.equal(page.reloads, 0, 'an empty fragment cannot start a reload loop');
  page.navigateFragment('#replacement-token');
  assert.equal(page.reloads, 0, 'a new identity cannot abandon the current controller');
  assert.equal(page.hash, '', 'the rejected incoming bearer is removed from the address');
  assert.equal(storage.get('masc.play.invite'), 'fixture-token');
  assert.match(page.get('status').textContent, /현재 연결을 먼저 끊은 뒤/);
  assert.equal(page.requests.some(request => request.method === 'POST'), false);
  await page.get('leave').handlers.click();
  assert.deepEqual(page.requests.filter(request => request.method === 'POST').map(request => request.url),
    ['/api/v1/play/session']);
  assert.equal(storage.size, 0);
  page.navigateFragment('#replacement-token');
  assert.equal(page.reloads, 1);
  const replacement = fixture(normalReply, { storage, hash: '#replacement-token' });
  await replacement.settle();
  assert.equal(storage.get('masc.play.invite'), 'replacement-token');
  assert.ok(replacement.requests.every(request => request.authorization === 'Bearer replacement-token'));
});

test('an uncertain release cannot be bypassed by opening a different invitation', async () => {
  const storage = new Map();
  const page = fixture(normalReply, { storage,
    sessionReply: () => { throw new Error('release acknowledgement lost'); } });
  await page.settle();
  await page.get('leave').handlers.click();
  page.navigateFragment('#replacement-token');
  assert.equal(page.reloads, 0);
  assert.equal(page.hash, '');
  assert.equal(storage.get('masc.play.invite'), 'fixture-token');
  assert.match(page.get('status').textContent, /초대 연결을 유지/);
  assert.match(page.get('status').textContent, /현재 연결을 먼저 끊은 뒤/);
  assert.equal(page.requests.filter(request => request.method === 'POST').length, 1);
});

test('opening the same invitation while connected reloads without changing its identity', async () => {
  const storage = new Map();
  const page = fixture(normalReply, { storage });
  await page.settle();
  page.navigateFragment('#fixture-token');
  assert.equal(page.reloads, 1);
  assert.equal(storage.get('masc.play.invite'), 'fixture-token');
  assert.equal(page.requests.some(request => request.method === 'POST'), false);
});

test('full-document invitation navigation preserves an existing controller identity', async () => {
  const storage = new Map([['masc.play.invite', 'existing-token']]);
  const page = fixture(normalReply, { storage, hash: '#replacement-token' });
  await page.settle();
  assert.equal(storage.get('masc.play.invite'), 'existing-token');
  assert.ok(page.requests.every(request => request.authorization === 'Bearer existing-token'));
  assert.equal(page.hash, '');
  assert.match(page.get('status').textContent, /현재 연결을 먼저 끊은 뒤/);
  await page.get('leave').handlers.click();
  assert.equal(storage.size, 0);
});

test('an old document cannot forget a replacement identity', async () => {
  const storage = new Map();
  const cached = fixture(request => request.url === '/api/v1/play/seat'
    ? response(seatOf({ controller: null })) : normalReply(request), { storage });
  await cached.settle();
  storage.set('masc.play.invite', 'replacement-token');
  await cached.get('leave').handlers.click();
  assert.equal(storage.get('masc.play.invite'), 'replacement-token');
  assert.equal(cached.requests.some(r => r.method === 'POST'), false);
});

test('late auth failure after disconnect cannot clear a later invitation', async () => {
  const storage = new Map();
  let deferred = false, completeSeat;
  const page = fixture(request => {
    if (deferred && request.url === '/api/v1/play/seat') {
      deferred = false;
      return new Promise(resolve => { completeSeat = resolve; });
    }
    return request.url === '/api/v1/play/seat'
      ? response(seatOf({ controller: null })) : normalReply(request);
  }, { storage });
  await page.settle();
  deferred = true;
  page.get('pass-to').handlers.focus();
  await page.settle();
  await page.get('leave').handlers.click();
  assert.equal(storage.size, 0);
  storage.set('masc.play.invite', 'later-token');
  completeSeat(response({}, 401));
  await page.settle();
  assert.equal(storage.get('masc.play.invite'), 'later-token');
});

test('failure to load a retained credential never deletes the unread identity', async () => {
  const storage = new Map([['masc.play.invite', 'unread-token']]);
  storage.get = () => { throw new Error('storage read unavailable'); };
  const page = fixture(normalReply, { storage, hash: '' });
  await page.settle();
  assert.equal(page.requests.length, 0);
  assert.equal(Map.prototype.get.call(storage, 'masc.play.invite'), 'unread-token');
});

test('credential removal failure keeps disconnect retryable and game input disabled', async () => {
  const storage = new Map();
  let connected = true;
  const page = fixture(request => request.url === '/api/v1/play/seat'
    ? response(seatOf({ connected })) : normalReply(request), { storage,
    sessionReply: ({ body }) => { connected = body.connected; return response({ ok:true, connected }); } });
  await page.settle();
  storage.delete = key => { if (key === 'masc.play.invite') throw new Error('storage revoked'); return Map.prototype.delete.call(storage, key); };
  await page.get('leave').handlers.click();
  assert.equal(connected, false);
  assert.equal(storage.get('masc.play.invite'), 'fixture-token');
  assert.match(page.get('status').textContent, /지우지 못/);
  assert.equal(page.get('leave').disabled, false);
  await page.snapshotChanged();
  assert.equal(page.padButton.disabled, true);
  assert.equal(page.requests.some(request => request.url === '/api/v1/play/session' && request.body.connected), false,
    'ordinary polling cannot reconnect a departed participant');
  storage.delete = key => Map.prototype.delete.call(storage, key);
  await page.get('leave').handlers.click();
  assert.equal(storage.size, 0);
});

test('opening a departed invitation reconnects explicitly without a game move', async () => {
  let connected = false;
  const page = fixture(request => request.url === '/api/v1/play/seat'
    ? response(seatOf({ connected, controller:null })) : normalReply(request), {
    sessionReply: ({ body }) => { connected = body.connected; return response({ ok:true, connected }); }
  });
  await page.settle();
  assert.deepEqual(page.requests.filter(request => request.method === 'POST').map(request => [request.url, request.body]),
    [['/api/v1/play/session', { connected:true }]]);
  assert.equal(page.padButton.disabled, false);
});

test('reloading after departure cleanup fails does not rejoin without an invitation fragment', async () => {
  const storage = new Map();
  let connected = true;
  const reply = request => request.url === '/api/v1/play/seat'
    ? response(seatOf({ connected, controller:null })) : normalReply(request);
  const sessionReply = ({ body }) => { connected = body.connected; return response({ ok:true, connected }); };
  const page = fixture(reply, { storage, sessionReply });
  await page.settle();
  storage.delete = key => { if (key === 'masc.play.invite') throw new Error('storage revoked'); return Map.prototype.delete.call(storage, key); };
  await page.get('leave').handlers.click();
  assert.equal(connected, false);
  const reloaded = fixture(reply, { storage, hash:'', sessionReply });
  await reloaded.settle();
  await reloaded.snapshotChanged();
  assert.equal(connected, false);
  assert.equal(reloaded.padButton.disabled, true);
  assert.equal(reloaded.requests.some(request => request.method === 'POST'), false);
  const reopened = fixture(reply, { storage, sessionReply });
  await reopened.settle();
  assert.equal(connected, true, 'explicitly opening the invitation still rejoins');
});

for (const reply of [
  response({ ok:true, connected:true }),
  response({ ok:true, connected:false }, 202),
  response({ code:'participation_unavailable', error:'departure recorded but release not confirmed' }, 503),
]) {
  test(`disconnect waits for its own final connected=false response (${reply.status})`, async () => {
    const storage = new Map();
    const page = fixture(normalReply, { storage, sessionReply:() => reply });
    await page.settle();
    await page.get('leave').handlers.click();
    assert.equal(storage.get('masc.play.invite'), 'fixture-token');
    assert.ok(storage.has('masc.play.pending'));
    assert.ok(storage.has('masc.play.departure'));
    assert.equal(page.padButton.disabled, true);
    const recovered = fixture(normalReply, { storage, hash:'' });
    await recovered.settle();
    assert.equal(recovered.requests.some(r => r.method === 'POST'), false);
  });
}

test('explicit reconnect retries transient refusals while the machine stays idle', async () => {
  let connected = false, attempts = 0;
  const page = fixture(request => request.url === '/api/v1/play/seat'
    ? response(seatOf({ connected, controller:null })) : normalReply(request), {
    sessionReply: ({ body }) => {
      if (++attempts < 3) return response({ code:'participation_unavailable', error:'participation unavailable' }, 503);
      connected = body.connected;
      return response({ ok:true, connected });
    }
  });
  await page.settle();
  assert.equal(attempts, 1, 'activity observation does not flood reconnect writes');
  await page.snapshotChanged();
  assert.equal(attempts, 2);
  await page.snapshotChanged();
  assert.equal(attempts, 3);
  assert.equal(page.padButton.disabled, false);
  await page.snapshotChanged();
  assert.equal(attempts, 3, 'successful reconnect settles the intent');
});

test('an old initial seat response cannot reconnect after a newer document disconnects', async () => {
  const storage = new Map();
  let completeSeat;
  const old = fixture(request => request.url === '/api/v1/play/seat'
    ? new Promise(resolve => { completeSeat = resolve; }) : normalReply(request), { storage });
  const current = fixture(normalReply, { storage, hash:'' });
  await current.settle();
  await current.get('leave').handlers.click();
  assert.equal(storage.size, 0);
  completeSeat(response(seatOf({ connected:false, controller:null })));
  await old.settle();
  assert.equal(old.requests.some(request => request.method === 'POST'), false);
  assert.equal(storage.size, 0);
});

test('a pending old operation cannot reactivate a departed invitation on reload', async () => {
  const storage = new Map([['masc.play.invite', 'fixture-token'],
    ['masc.play.pending', JSON.stringify({ token:'fixture-token', operation:'old' })]]);
  const page = fixture(request => request.url === '/api/v1/play/seat'
    ? response(seatOf({ connected:false })) : normalReply(request), { storage, hash:'' });
  await page.settle();
  assert.equal(page.requests.some(request => request.method === 'POST'), false);
  assert.equal(page.padButton.disabled, true);
});

test('missing participation authority is not treated as a connected session', async () => {
  const page = fixture(request => request.url === '/api/v1/play/seat'
    ? response(seatOf({ connected:undefined })) : normalReply(request));
  await page.settle();
  assert.equal(page.padButton.disabled, true);
  assert.match(page.get('status').textContent, /자리 정보를 읽지 못/);
});

test('a reopened departed invitation reconnects after a transient initial seat failure', async () => {
  let reads = 0, connected = false;
  const page = fixture(request => request.url === '/api/v1/play/seat'
    ? ++reads === 1 ? response({}, 503) : response(seatOf({ connected, controller:null })) : normalReply(request), {
    sessionReply: ({ body }) => { connected = body.connected; return response({ ok:true, connected }); }
  });
  await page.settle();
  assert.ok(reads >= 2, 'first activity recovers the failed initial seat immediately');
  assert.equal(page.padButton.disabled, false);
  assert.deepEqual(page.requests.filter(request => request.method === 'POST').map(request => request.body), [{ connected:true }]);
  await page.snapshotChanged();
  assert.equal(page.requests.filter(request => request.method === 'POST').length, 1);
});

for (const failingKey of ['masc.play.room.draft', 'masc.play.room.clients', 'masc.play.invite']) {
  test(`disconnect retains retryable authority when deleting ${failingKey} fails`, async () => {
    const storage = new Map();
    let connected = true;
    const page = fixture(request => request.url === '/api/v1/play/seat'
      ? response(seatOf({ connected })) : normalReply(request), { storage,
      sessionReply: ({ body }) => { connected = body.connected; return response({ ok:true, connected }); } });
    await page.settle();
    page.get('chat-text').value = 'a retained private draft';
    page.get('chat-text').handlers.input();
    const draft = storage.get('masc.play.room.draft');
    const removed = [];
    storage.delete = key => {
      removed.push(key);
      if (key === failingKey) throw new Error('storage deletion refused');
      return Map.prototype.delete.call(storage, key);
    };
    await page.get('leave').handlers.click();
    assert.equal(connected, false);
    assert.equal(storage.get('masc.play.invite'), 'fixture-token');
    const relevant = removed.filter(key => key !== 'masc.play.pending');
    assert.deepEqual(relevant, failingKey === 'masc.play.room.draft'
      ? ['masc.play.room.draft'] : failingKey === 'masc.play.room.clients'
        ? ['masc.play.room.draft', 'masc.play.room.clients']
        : ['masc.play.room.draft', 'masc.play.room.clients', 'masc.play.invite']);
    assert.equal(storage.get('masc.play.room.draft'), failingKey === 'masc.play.room.draft' ? draft : undefined);
    assert.equal(page.get('chat-text').disabled, true);
    assert.equal(page.padButton.disabled, true);
    const roomRequests = page.roomRequests.length;
    page.get('chat-text').value = 'must not overwrite or send after departure';
    page.get('chat-text').handlers.input();
    page.get('chat-send').handlers.click();
    await page.refreshRoom();
    await page.roomChanged();
    await page.snapshotChanged();
    assert.equal(page.roomRequests.length, roomRequests, 'confirmed departure stops chat and presence even when storage remains');
    assert.equal(page.get('chat-text').disabled, true, 'ordinary seat reads cannot reopen chat');
    assert.equal(storage.get('masc.play.room.draft'), failingKey === 'masc.play.room.draft' ? draft : undefined);
    storage.delete = key => Map.prototype.delete.call(storage, key);
    await page.get('leave').handlers.click();
    assert.equal(storage.size, 0, 'retry removes every saved bearer, including the draft');
  });
}

test('disconnect after ordinary reload leaves every client even without a pending message', async () => {
  const storage = new Map();
  const first = fixture(gameReply, { storage });
  await first.settle();
  assert.equal(storage.has('masc.play.room.draft'), false);
  const second = fixture(gameReply, { storage, hash:'' });
  await second.settle();
  const third = fixture(gameReply, { storage, hash:'' });
  await third.settle();
  await third.get('leave').handlers.click();
  assert.deepEqual(new Set(third.roomRequests.filter(r => r.body.action === 'leave').map(r => r.body.client_id)),
    new Set([first, second, third].map(page => page.roomRequests[0].body.client_id)));
  assert.equal(storage.size, 0);
});

for (const failingKey of ['masc.play.room.draft', 'masc.play.room.clients', 'masc.play.invite']) {
  test(`ordinary reload cannot renew room presence after departure with failed ${failingKey} cleanup`, async () => {
    const storage = new Map();
    let connected = true;
    const reply = request => request.url === '/api/v1/play/seat'
      ? response(seatOf({ connected })) : gameReply(request);
    const sessionReply = ({ body }) => { connected = body.connected; return response({ok:true, connected}); };
    const page = fixture(reply, { storage, sessionReply });
    await page.settle();
    storage.delete = key => { if (key === failingKey) throw new Error('delete refused'); return Map.prototype.delete.call(storage, key); };
    await page.get('leave').handlers.click();
    assert.equal(connected, false);
    const reloaded = fixture(reply, { storage, hash:'', sessionReply });
    await reloaded.settle();
    await reloaded.roomChanged();
    assert.equal(reloaded.roomRequests.length, 0);
    assert.equal(reloaded.get('chat-text').disabled, true);
    assert.equal(reloaded.get('chat-send').disabled, true);
    storage.delete = key => Map.prototype.delete.call(storage, key);
    const reopened = fixture(reply, { storage, sessionReply });
    await reopened.settle();
    await reopened.roomChanged();
    assert.equal(connected, true, 'an explicit invitation may reconnect');
    assert.equal(reopened.get('chat-text').disabled, false);
    assert.ok(reopened.roomRequests.some(r => r.body.action === 'read'));
    await reopened.get('leave').handlers.click();
    assert.equal(storage.size, 0);
  });
}

for (const ledger of ['{broken', '[null]', '{}']) {
  test(`an unreadable presence ledger ${ledger} does not block atomic departure`, async () => {
    const storage = new Map([['masc.play.room.clients', ledger]]);
    const page = fixture(gameReply, { storage });
    await page.settle();
    await page.get('leave').handlers.click();
    assert.ok(page.requests.some(r => r.body?.connected === false));
    assert.equal(storage.size, 0);
  });
}

for (const status of [401, 403]) {
  test(`storage-blocked observation ends on terminal authentication ${status}`, async () => {
    const storage = new Map([['masc.play.invite', 'unread-identity']]);
    storage.get = () => { throw new Error('storage blocked'); };
    const page = fixture(() => response({}, status), { storage });
    await page.settle();
    assert.match(page.get('turn').textContent, /초대가 끝났거나 회수/);
    assert.equal(page.get('leave').disabled, true);
    assert.equal(page.requests.length, 3, 'seat, roster and frame start independently');
    await page.roomChanged();
    assert.equal(page.requests.length, 3, 'closed observation sends no further traffic');
    assert.equal(Map.prototype.get.call(storage, 'masc.play.invite'), 'unread-identity');
  });
}

test('disconnect does not wait for an initial seat read that never answers', async () => {
  const storage = new Map();
  let finishSeat;
  const page = fixture(request => request.url === '/api/v1/play/seat'
    ? new Promise(resolve => { finishSeat = () => resolve(response(seatOf({ connected:false }))); })
    : normalReply(request), { storage });
  await page.settle();
  let completed = false;
  page.get('leave').handlers.click().then(() => { completed = true; });
  await page.settle();
  assert.equal(completed, true);
  assert.equal(storage.size, 0);
  assert.deepEqual(page.requests.filter(request => request.method === 'POST').map(request => request.body), [{ connected:false }]);
  finishSeat();
  await page.settle();
  assert.equal(page.requests.filter(request => request.method === 'POST').length, 1, 'late seat cannot reconnect');
});

test('disconnect drains an already admitted reconnect before departing', async () => {
  const storage = new Map();
  let finishReconnect;
  const page = fixture(request => request.url === '/api/v1/play/seat'
    ? response(seatOf({ connected:false })) : normalReply(request), { storage,
    sessionReply: ({ body }) => body.connected
      ? new Promise(resolve => { finishReconnect = () => resolve(response({ ok:true, connected:true })); })
      : response({ ok:true, connected:false }) });
  await page.settle();
  let completed = false;
  page.get('leave').handlers.click().then(() => { completed = true; });
  await page.settle();
  assert.equal(completed, false);
  assert.equal(page.requests.filter(request => request.method === 'POST').length, 1);
  finishReconnect();
  await page.settle();
  assert.equal(completed, true);
  assert.deepEqual(page.requests.filter(request => request.method === 'POST').map(request => request.body),
    [{ connected:true }, { connected:false }]);
  assert.equal(storage.size, 0);
});

test('first observed activity reconnects a departed invitation after a transient initial seat failure', async () => {
  let reads = 0, connected = false;
  const page = fixture(request => request.url === '/api/v1/play/seat'
    ? ++reads === 1 ? response({}, 503) : response(seatOf({ connected, controller:null })) : normalReply(request), {
    sessionReply: ({ body }) => { connected = body.connected; return response({ ok:true, connected }); }
  });
  await page.settle();
  assert.equal(reads, 3, 'initial failure, immediate activity read, and connected confirmation');
  assert.equal(page.padButton.disabled, false);
  assert.deepEqual(page.requests.filter(request => request.method === 'POST').map(request => request.body), [{ connected:true }]);
  await page.snapshotChanged();
  assert.equal(page.requests.filter(request => request.method === 'POST').length, 1);
});

test('an in-flight explicit reconnect is not duplicated by seat invalidations', async () => {
  let finish, attempts = 0;
  const page = fixture(request => request.url === '/api/v1/play/seat'
    ? response(seatOf({ connected:false })) : gameReply(request), {
    sessionReply: () => { attempts++; return new Promise(resolve => { finish = () => resolve(response({ok:false}, 409)); }); }
  });
  await page.settle(); await page.seatsChanged(); await page.seatsChanged();
  assert.equal(attempts, 1);
  finish(); await page.settle();
});

for (const explicit of [true, false]) {
  test('empty-machine frames preserve delayed ' + (explicit ? 'explicit reconnect' : 'departed reload') + ' authority', async () => {
    let finish, reads = 0, connected = false;
    const storage = new Map([['masc.play.invite', 'fixture-token']]);
    const page = fixture(request => {
      if (request.url === '/api/v1/play/seat') return ++reads === 1
        ? new Promise(resolve => { finish = resolve; })
        : response(seatOf({ connected, machine:false, controller:null, saves_name:null }));
      if (request.url.includes('/lane-addons/live')) return response({ state:'no_machine', activity:[] });
      return gameReply(request);
    }, { storage, hash:explicit ? '#fixture-token' : '', sessionReply: ({ body }) => {
      connected = body.connected;
      return response({ ok:true, connected });
    } });
    await page.settle();
    await page.machineChanged(300);
    await page.machineChanged(300);
    finish(response(seatOf({ connected:false, machine:false, controller:null, saves_name:null })));
    await page.settle();
    const reconnects = page.requests.filter(request => request.url === '/api/v1/play/session');
    assert.equal(reconnects.length, explicit ? 1 : 0);
    assert.equal(page.get('chat-text').disabled, !explicit);
    assert.equal(page.get('send-text').disabled, true, 'no game is available for input');
    if (!explicit) {
      const before = page.roomRequests.length;
      await page.roomChanged();
      assert.equal(page.roomRequests.length, before, 'departed identity no longer renews presence');
    }
  });
}

for (const watched of ['dos', 'msx']) for (const initiallyConnected of [true, false]) {
  test(`${watched} observes external departure and reconnection without game activity from ${initiallyConnected}`, async () => {
    const storage = new Map([['masc.play.invite', 'fixture-token']]);
    let connected = initiallyConnected;
    const page = fixture(request => request.url === '/api/v1/play/seat'
      ? response(seatOf({ connected, controller:null }))
      : request.url.includes('/live?') ? response({ ...frame, activity:[] }) : gameReply(request), {storage, hash:''});
    await page.settle();
    if (watched === 'msx') {
      page.get('machine-view').value = watched;
      page.get('machine-view').handlers.change();
      await page.settle();
    }
    assert.equal(page.get('chat-text').disabled, !connected);
    const reads = () => page.requests.filter(r => r.url === '/api/v1/play/seat').length;
    const before = reads();
    connected = !connected;
    await page.seatsChanged();
    assert.equal(reads(), before + 1);
    assert.equal(page.get('chat-text').disabled, !connected);
    assert.equal(page.padButton.disabled, watched === 'msx' || !connected);
    const roomReads = page.roomRequests.length;
    await page.roomChanged();
    assert.equal(page.roomRequests.length, roomReads + (connected ? 1 : 0), 'room presence follows observed participation');
    connected = !connected;
    await page.snapshotChanged();
    assert.equal(page.get('chat-text').disabled, !connected, 'observed departure is reversible by an external reconnect');
    assert.equal(page.padButton.disabled, watched === 'msx' || !connected);
    assert.equal(page.requests.some(r => r.method === 'POST'), false, 'observation never changes participation itself');
  });
}

for (const status of [401, 403]) {
  test(`terminal ${status} retires an initialized page after storage access is revoked`, async () => {
    let blocked = false;
    let rejected = false;
    const backing = new Map();
    const storage = {
      get(key) { if (blocked) throw new Error('storage revoked'); return backing.get(key); },
      set(key, value) { if (blocked) throw new Error('storage revoked'); backing.set(key, value); },
      delete(key) { if (blocked) throw new Error('storage revoked'); return backing.delete(key); },
    };
    const page = fixture(({url}) => {
      if (rejected) return response({}, status);
      if (url === '/api/v1/play/seat') return response(seat);
      if (url === '/api/v1/play/pad') return response(layout);
      return gameReply({ url });
    }, {storage});
    await page.settle();
    blocked = true; rejected = true;
    await page.snapshotChanged();
    await page.settle();
    assert.equal(page.evaluate('authRejected'), true, 'rejected bearer is retired independently of storage cleanup');
    const count = page.requests.length;
    await page.seatsChanged();
    assert.equal(page.requests.length, count, 'invalid bearer does not keep polling');
    assert.equal(page.get('send-text').disabled, true);
    assert.ok(backing.size > 0, 'inaccessible persisted evidence remains intact');
  });
}

test('explicit reconnect retries departure-marker cleanup after storage recovers', async () => {
  const storage = new Map([['masc.play.invite', 'fixture-token'], ['masc.play.departure', 'pending']]);
  let failRemoval = true;
  storage.delete = key => {
    if (key === 'masc.play.departure' && failRemoval) throw new Error('departure cleanup unavailable');
    return Map.prototype.delete.call(storage, key);
  };
  let holdFrame = false;
  const page = fixture(request => holdFrame && request.url.includes('/live?')
    ? new Promise(() => {}) : gameReply(request), { storage });
  await page.settle();
  assert.equal(storage.get('masc.play.departure'), 'pending');
  assert.equal(page.get('chat-text').disabled, true);
  assert.equal(page.padButton.disabled, true);
  failRemoval = false;
  holdFrame = true;
  void page.machineChanged(300);
  await page.settle();
  await page.seatsChanged();
  assert.equal(storage.has('masc.play.departure'), false, 'retained reopen intent retries cleanup on independent seat timer while live is stalled');
  assert.equal(page.get('chat-text').disabled, false);
  assert.equal(page.padButton.disabled, false);
  page.get('chat-text').value = 'rejoined room';
  page.get('chat-send').handlers.click();
  await page.settle();
  assert.equal(page.roomRequests.filter(r => r.body.action === 'say').length, 1);
});

test('external reconnect recovers room authority while the live-frame request is stalled', async () => {
  let connected = false;
  let seats = 0;
  const page = fixture(request => {
    if (request.url === '/api/v1/play/seat') {
      seats += 1;
      return response(seatOf({ connected }));
    }
    if (request.url.includes('_capture')) return new Promise(() => {});
    return gameReply(request);
  }, { hash:'', storage:new Map([['masc.play.invite', 'fixture-token']]) });
  await page.settle();
  assert.equal(seats, 1);
  connected = true;
  await page.seatsChanged();
  assert.equal(seats, 2, 'stalled frame did not stop seat observation');
  await page.refreshRoom();
  assert.ok(page.roomRequests.length > 0, 'same invitation reconnect restores room observation');
  assert.equal(page.get('chat-text').disabled, false);
});

test('MSX departed observation does not advertise participation', async () => {
  const f=fixture(({url}) => gameReply({ url }));
  await f.settle();
  f.evaluate("viewMachine='msx'; connected=false; renderTurn()");
  assert.match(f.get('turn').textContent,/끊겨/);
  assert.doesNotMatch(f.get('turn').textContent,/참여할 수/);
});

for (const ending of ['disconnect', 'seat rejection']) {
  test(`${ending} aborts a stalled live frame and its linked seat read`, async () => {
    // Like fetch, a stalled request settles only when its signal aborts.
    const stall = signal => new Promise((_, reject) =>
      signal.addEventListener('abort', () => reject(signal.reason), { once:true }));
    let hold = false, stalledFrame = null, stalledSeat = null;
    const page = fixture((request, signal) => {
      if (hold && request.url.startsWith('/api/v1/lane-addons/live')) {
        stalledFrame = signal;
        return stall(signal);
      }
      if (request.url === '/api/v1/play/seat') {
        if (stalledFrame !== null && ending === 'seat rejection') return response({}, 401);
        if (stalledFrame !== null && stalledSeat === null) { stalledSeat = signal; return stall(signal); }
        return response(seatOf({ controller: null }));
      }
      return normalReply(request);
    });
    await page.settle();
    hold = true;
    const polled = page.snapshotChanged();
    await page.settle();
    assert.ok(stalledFrame !== null && !stalledFrame.aborted, 'the live read is stalled');
    await page.seatsChanged();
    if (ending === 'disconnect') {
      assert.ok(stalledSeat !== null && !stalledSeat.aborted, 'the linked seat read is stalled');
      await page.get('leave').handlers.click();
      await page.settle();
    }
    await polled;
    assert.equal(page.evaluate('ended'), true);
    assert.equal(stalledFrame.aborted, true, 'the ended page closes its live read');
    if (stalledSeat !== null) assert.equal(stalledSeat.aborted, true, 'the linked seat read closes with it');
    assert.equal(page.evaluate('frameTimer'), null);
  });
}

test('quiet observation retries a settled transient reconnect refusal through a fresh snapshot', async () => {
  let connected = false, writes = 0;
  const page = fixture(request => request.url === '/api/v1/play/seat'
    ? response(seatOf({ connected })) : gameReply(request), { sessionReply: () => {
      if (++writes === 1) return response({ code:'participation_unavailable', error:'storage unavailable' }, 503);
      connected = true;
      return response({ ok:true, connected:true });
    } });
  await page.settle(); assert.equal(writes, 1);
  await page.reconnect();
  assert.equal(writes, 2);
  assert.equal(page.padButton.disabled, false);
  assert.equal(page.idleTimerCount, 0);
});
