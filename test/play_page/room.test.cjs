// The shared conversation: speaking, receipts, history and what a reload keeps.
const assert = require('node:assert/strict');
const test = require('node:test');
const { seatOf, response, emptyRoom, postedRoom, gameReply, fixture, normalReply } = require('./fixture.cjs');

const roomMessage = (id, text, who = 'keeper-a') => ({ id, text, who, at:1, speaker:'keeper', machine:'dos' });

function roomViewport(page) {
  const list = page.get('room-messages');
  list.rowHeight = 20;
  list.clientHeight = 60;
  list.scrollTop = 0;
  list.getBoundingClientRect = () => ({ top:100, bottom:160 });
  Object.defineProperty(list, 'scrollHeight', { get:() => list.children.length * list.rowHeight });
  return list;
}

test('a spectator can speak with several Keepers without moving another controller', async () => {
  const messages = [roomMessage(1, 'ready'), roomMessage(2, 'watching', 'keeper-b')];
  const page = fixture(request => request.url === '/api/v1/play/seat'
    ? response(seatOf({ controller:'operator' })) : gameReply(request), {
    roomReply: ({ body }) => {
      const snapshot = body.action === 'say' ? postedRoom(body, 3) : emptyRoom;
      if (body.action === 'say') messages.push(snapshot.messages[0]);
      return response({ ...snapshot, messages, members:[
        { name:'keeper-a', speaker:'keeper', machine:'dos', seen_at:1 },
        { name:'keeper-b', speaker:'keeper', machine:'msx', seen_at:1 }] });
    }
  });
  await page.settle();
  assert.match(page.get('room-members').textContent, /keeper-a.*keeper-b/);
  assert.equal(page.get('send-text').disabled, true);
  assert.equal(page.get('chat-text').disabled, false);
  page.get('chat-text').value = '같이 볼게요';
  page.get('chat-send').handlers.click();
  await page.settle();
  assert.equal(page.get('chat-text').value, '');
  assert.equal(page.get('room-messages').children.length, 3);
  assert.equal(page.requests.some(request => request.method === 'POST'), false);
});

test('an uncertain public message preserves its exact receipt and draft through reload', async () => {
  const storage = new Map();
  const sends = [];
  const roomReply = ({ body }) => {
    if (body.action === 'say') {
      sends.push(body);
      if (sends.length === 1) throw new Error('acknowledgment lost');
      return response(postedRoom(body));
    }
    return response(emptyRoom);
  };
  const first = fixture(gameReply, { storage, roomReply });
  await first.settle();
  first.get('chat-text').value = 'Only once';
  first.get('chat-send').handlers.click();
  await first.settle();
  assert.equal(first.get('chat-text').value, 'Only once');
  assert.match(first.get('room-status').textContent, /확인하지 못/);
  const reloaded = fixture(gameReply, { storage, hash:'', roomReply });
  await reloaded.settle();
  assert.equal(reloaded.get('chat-text').value, 'Only once');
  const saved = storage.get('masc.play.room.draft');
  await reloaded.get('leave').handlers.click();
  assert.equal(storage.get('masc.play.room.draft'), saved, 'disconnect preserves the unknown receipt after reload');
  assert.equal(storage.get('masc.play.invite'), 'fixture-token');
  assert.equal(reloaded.requests.some(request => request.method === 'POST'), false);
  reloaded.get('chat-send').handlers.click();
  await reloaded.settle();
  assert.deepEqual(sends[1], sends[0]);
  assert.equal(reloaded.get('chat-text').value, '');
  assert.notEqual(first.roomRequests[0].body.client_id, reloaded.roomRequests[0].body.client_id);
  await reloaded.get('leave').handlers.click();
  assert.deepEqual(new Set(reloaded.roomRequests.filter(request => request.body.action === 'leave')
    .map(request => request.body.client_id)), new Set([sends[0].client_id, reloaded.roomRequests[0].body.client_id]),
    'disconnect leaves both the fresh document and recovered send clients');
});

test('a read page, mismatch, timeout or contradictory reply keeps the same send across reload', async () => {
  const storage = new Map();
  const sends = [];
  const replies = [
    page => response({ ...page, posted:undefined }),
    page => response(page, 202),
    page => response(page, 408),
    page => response({ ...page, error:'busy' }),
    page => response({ ...page, posted:{ ...page.posted, client_id:'another-tab' } }),
    page => response({ ...page, posted:{ ...page.posted, message_id:'another-line' } }),
    page => response({ ...page, messages:[{ ...page.messages[0], text:'another post' }] }),
    page => response({ ...page, messages:[], has_more:true }),
  ];
  const roomReply = ({ body }) => {
    if (body.action !== 'say') return response(emptyRoom);
    sends.push(body);
    const page = postedRoom(body);
    return replies.length ? replies.shift()(page) : response(page);
  };
  const first = fixture(gameReply, { storage, roomReply });
  await first.settle();
  first.get('chat-text').value = 'exact line';
  while (replies.length) {
    const before = replies.length;
    first.get('chat-send').handlers.click();
    await first.settle();
    assert.equal(replies.length, before - 1);
    assert.equal(first.get('chat-text').value, 'exact line');
    assert.equal(JSON.parse(storage.get('masc.play.room.draft')).pending.message_id, sends[0].message_id);
  }
  const reloaded = fixture(gameReply, { storage, hash:'', roomReply });
  await reloaded.settle();
  reloaded.get('chat-send').handlers.click();
  await reloaded.settle();
  assert.equal(sends.length, 9);
  for (const body of sends) assert.deepEqual(body, sends[0]);
  assert.equal(reloaded.get('chat-text').value, '');
  assert.equal(JSON.parse(storage.get('masc.play.room.draft')).pending, null);
});

test('revocation on retry does not settle the first attempt', async () => {
  const storage = new Map();
  let attempts = 0;
  const page = fixture(gameReply, { storage, roomReply: ({ body }) => {
    if (body.action !== 'say') return response(emptyRoom);
    return ++attempts === 1 ? response(emptyRoom) : response({ error:'revoked' }, 403);
  } });
  await page.settle();
  page.get('chat-text').value = 'uncertain';
  page.get('chat-send').handlers.click();
  await page.settle();
  const pending = JSON.parse(storage.get('masc.play.room.draft')).pending;
  page.get('chat-send').handlers.click();
  await page.settle();
  await page.get('leave').handlers.click();
  assert.equal(attempts, 2);
  assert.equal(pending.text, 'uncertain');
  assert.deepEqual(JSON.parse(storage.get('masc.play.room.draft')).pending, pending);
});

test('an edited next draft cannot replace the unconfirmed public message after reload', async () => {
  const storage = new Map();
  const sends = [];
  const roomReply = ({ body }) => {
    if (body.action === 'say') {
      sends.push(body);
      if (sends.length === 1) throw new Error('first outcome unknown');
      return response(postedRoom(body, sends.length));
    }
    return response(emptyRoom);
  };
  const first = fixture(gameReply, { storage, roomReply });
  await first.settle();
  first.get('chat-text').value = 'first public message';
  first.get('chat-send').handlers.click();
  await first.settle();
  first.get('chat-text').value = 'next draft';
  first.get('chat-text').handlers.input();
  const reloaded = fixture(gameReply, { storage, hash:'', roomReply });
  await reloaded.settle();
  const retryLabel = reloaded.get('chat-send').textContent;
  reloaded.get('chat-send').handlers.click();
  await reloaded.settle();
  assert.deepEqual(sends[1], sends[0], 'retry reconciles the original payload and receipt first');
  assert.match(retryLabel, /이전.*확인/);
  assert.equal(reloaded.get('chat-text').value, 'next draft');
  assert.equal(JSON.parse(storage.get('masc.play.room.draft')).pending, null);
  reloaded.get('chat-send').handlers.click();
  await reloaded.settle();
  assert.equal(sends[2].text, 'next draft');
  assert.notEqual(sends[2].message_id, sends[0].message_id);
  assert.equal(reloaded.get('chat-text').value, '');
});

test('an empty next draft still allows reconciliation of an uncertain public message', async () => {
  let calls = 0;
  const page = fixture(gameReply, { roomReply: ({ body }) => {
    if (body.action === 'say' && ++calls === 1) throw new Error('unknown result');
    return response(body.action === 'say' ? postedRoom(body) : emptyRoom);
  } });
  await page.settle();
  page.get('chat-text').value = 'keep this receipt';
  page.get('chat-send').handlers.click();
  await page.settle();
  page.get('chat-text').value = '';
  page.get('chat-text').handlers.input();
  assert.equal(page.get('chat-send').disabled, false);
  page.get('chat-send').handlers.click();
  await page.settle();
  const sends = page.roomRequests.filter(request => request.body.action === 'say');
  assert.equal(sends.length, 2);
  assert.deepEqual(sends[1].body, sends[0].body);
  assert.equal(page.get('chat-text').value, '');
});

for (const blocked of ['/api/v1/play/seat', '/api/v1/lane-addons/live']) {
  test('room presence and conversation continue while ' + blocked + ' never answers', async () => {
    let messages = [];
    const page = fixture(request => request.url.startsWith(blocked)
      ? new Promise(() => {}) : gameReply(request), {
      roomReply: () => response({ ...emptyRoom, messages }),
    });
    await page.settle();
    assert.equal(page.roomRequests.length, 1, 'the room starts before the first seat read settles');
    for (let id = 1; id <= 2; id += 1) {
      messages = [roomMessage(id, 'Keeper message ' + id)];
      await page.roomChanged();
      assert.equal(page.get('room-messages').children[0].children[1].textContent, 'Keeper message ' + id);
    }
    assert.equal(page.roomRequests.length, 3, 'independent refreshes renew presence');
    assert.equal(new Set(page.roomRequests.map(request => request.body.client_id)).size, 1);
  });
}

test('public chat reserves one send while preserving edits made during its acknowledgment', async () => {
  let finish;
  const page = fixture(gameReply, { roomReply: ({ body }) => body.action === 'say'
    ? new Promise(resolve => { finish = () => resolve(response(postedRoom(body))); }) : response(emptyRoom) });
  await page.settle();
  page.get('chat-text').value = 'first';
  page.get('chat-send').handlers.click();
  page.get('chat-send').handlers.click();
  await page.settle();
  page.get('chat-text').value = 'second';
  finish();
  await page.settle();
  assert.equal(page.roomRequests.filter(request => request.body.action === 'say').length, 1);
  assert.equal(page.get('chat-text').value, 'second');
});

test('MSX observation uses the same room and never takes the DOS controller', async () => {
  const page = fixture(request => request.url.includes('msx_capture')
    ? response({ state:'no_machine' }) : gameReply(request));
  await page.settle();
  page.get('machine-view').value = 'msx';
  page.get('machine-view').handlers.change();
  await page.settle();
  await page.snapshotChanged();
  assert.match(page.get('turn').textContent, /MSX/);
  assert.equal(page.get('game-controls').hidden, true);
  assert.ok(page.requests.some(request => request.url.includes('msx_capture')));
  page.get('chat-text').value = 'MSX에서도 같이';
  page.get('chat-send').handlers.click();
  await page.settle();
  assert.equal(page.roomRequests.find(request => request.body.action === 'say').body.machine, 'msx');
  assert.equal(page.requests.some(request => request.method === 'POST'), false);
});

test('public chat preserves a Korean IME composition on Enter', async () => {
  const page = fixture(gameReply);
  await page.settle();
  page.get('chat-text').value = '한글';
  page.get('chat-text').handlers.keydown({ key:'Enter', isComposing:true, preventDefault() { throw new Error('composition consumed'); } });
  await page.settle();
  assert.equal(page.roomRequests.some(request => request.body.action === 'say'), false);
});

test('an unsettled game write still permits public conversation without clearing its receipt', async () => {
  const marker = JSON.stringify({ token:'fixture-token', operation:'unconfirmed' });
  const storage = new Map([['masc.play.invite', 'fixture-token'], ['masc.play.pending', marker]]);
  const page = fixture(gameReply, { storage, hash:'' });
  await page.settle();
  assert.equal(page.padButton.disabled, true);
  assert.equal(page.get('chat-text').disabled, false);
  page.get('chat-text').value = '입력 결과를 확인해 주세요';
  page.get('chat-send').handlers.click();
  await page.settle();
  assert.equal(page.roomRequests.find(request => request.body.action === 'say').body.text, '입력 결과를 확인해 주세요');
  assert.equal(page.get('chat-text').value, '');
  assert.equal(storage.get('masc.play.pending'), marker);
  await page.get('leave').handlers.click();
  assert.equal(storage.get('masc.play.invite'), 'fixture-token');
  assert.equal(page.requests.some(request => request.method === 'POST'), false);
});

test('an old room document cannot send or overwrite a replacement invitation draft', async () => {
  const storage = new Map();
  const page = fixture(gameReply, { storage });
  await page.settle();
  const replacement = JSON.stringify({ token:'replacement-token', text:'new draft', pending:null });
  storage.set('masc.play.invite', 'replacement-token');
  storage.set('masc.play.room.draft', replacement);
  page.restoreFromCache();
  page.get('chat-text').value = 'old document';
  page.get('chat-text').handlers.input();
  page.get('chat-send').handlers.click();
  await page.settle();
  await page.get('leave').handlers.click();
  assert.equal(page.reloads, 1);
  assert.equal(page.roomRequests.some(request => request.body.action === 'say'), false);
  assert.equal(storage.get('masc.play.room.draft'), replacement);
  assert.equal(storage.get('masc.play.invite'), 'replacement-token');
  assert.equal(page.get('chat-text').disabled, true);
});

test('a late room acknowledgment and disconnect cannot erase a newer document draft', async () => {
  const storage = new Map();
  let acknowledge;
  const first = fixture(normalReply, { storage, roomReply: ({ body }) => body.action === 'say'
    ? new Promise(resolve => { acknowledge = () => resolve(response(postedRoom(body))); }) : response(emptyRoom) });
  await first.settle();
  first.get('chat-text').value = 'first message';
  first.get('chat-send').handlers.click();
  await first.settle();
  const newer = fixture(normalReply, { storage, hash:'' });
  await newer.settle();
  newer.get('chat-text').value = 'newer draft';
  newer.get('chat-text').handlers.input();
  const saved = storage.get('masc.play.room.draft');
  acknowledge();
  await first.settle();
  await first.get('leave').handlers.click();
  assert.equal(storage.get('masc.play.room.draft'), saved);
  assert.equal(storage.get('masc.play.invite'), 'fixture-token');
  assert.equal(first.requests.some(request => request.method === 'POST'), false);
  assert.match(first.get('room-status').textContent, /새로고침/);
  await newer.get('leave').handlers.click();
  assert.equal(storage.get('masc.play.room.draft'), saved);
  newer.get('chat-send').handlers.click();
  await newer.settle();
  assert.equal(newer.get('chat-text').value, 'newer draft');
  await newer.get('leave').handlers.click();
  assert.equal(storage.size, 0, 'confirmed pending message permits departure');
});

test('a user send bypasses a hung room read and ignores its late response', async () => {
  let finishRead, readSignal;
  const page = fixture(gameReply, { roomReply: ({ body }, signal) => {
    if (body.action === 'read') {
      readSignal = signal;
      return new Promise(resolve => { finishRead = () => resolve(response({ ...emptyRoom, messages:[] })); });
    }
    return response(postedRoom(body));
  } });
  await page.settle();
  page.get('chat-text').value = 'without waiting for read';
  page.get('chat-send').handlers.click();
  await page.settle();
  assert.equal(readSignal.aborted, true);
  assert.equal(page.roomRequests.filter(request => request.body.action === 'say').length, 1);
  assert.equal(page.get('chat-text').value, '');
  assert.equal(page.get('room-messages').children[0].children[1].textContent, 'without waiting for read');
  finishRead();
  await page.settle();
  assert.equal(page.get('room-messages').children[0].children[1].textContent, 'without waiting for read');
});

test('a committed room invalidation replaces a hung observation without replaying speech', async () => {
  let attempts = 0, oldSignal;
  const page = fixture(gameReply, { roomReply: (_request, signal) => {
    if (++attempts === 1) { oldSignal = signal; return new Promise(() => {}); }
    return response({ ...emptyRoom, messages:[roomMessage(1, 'recovered')] });
  } });
  await page.settle();
  await page.roomChanged();
  assert.equal(oldSignal.aborted, true);
  assert.equal(page.get('room-messages').children[0].children[1].textContent, 'recovered');
  assert.equal(page.roomRequests.some(r => r.body?.action === 'say'), false);
});

test('a read started during a send cannot overwrite the acknowledged message', async () => {
  let finishSend, finishRead, readSignal, reads = 0;
  const page = fixture(gameReply, { roomReply: ({ body }, signal) => {
    if (body.action === 'say') return new Promise(resolve => {
      finishSend = () => resolve(response(postedRoom(body)));
    });
    if (++reads === 1) return response(emptyRoom);
    readSignal = signal;
    return new Promise(resolve => { finishRead = () => resolve(response(emptyRoom)); });
  } });
  await page.settle();
  page.get('chat-text').value = 'acknowledged';
  page.get('chat-send').handlers.click();
  await page.settle();
  await page.roomChanged();
  finishSend();
  await page.settle();
  assert.equal(readSignal.aborted, true);
  finishRead();
  await page.settle();
  assert.equal(page.get('room-messages').children[0].children[1].textContent, 'acknowledged');
});

test('a public message bypasses a hung read and preserves its next draft', async () => {
  const storage = new Map();
  let finishRead;
  const page = fixture(gameReply, { storage, roomReply: ({ body }) => body.action === 'read'
    ? new Promise(resolve => { finishRead = () => resolve(response(emptyRoom)); }) : response(postedRoom(body)) });
  await page.settle();
  page.get('chat-text').value = 'admitted message';
  page.get('chat-send').handlers.click();
  await page.settle();
  page.get('chat-text').value = 'next draft';
  page.get('chat-text').handlers.input();
  finishRead();
  await page.settle();
  const sends = page.roomRequests.filter(request => request.body.action === 'say');
  assert.equal(sends.length, 1);
  assert.equal(sends[0].body.text, 'admitted message');
  assert.equal(page.get('chat-text').value, 'next draft');
  assert.equal(JSON.parse(storage.get('masc.play.room.draft')).text, 'next draft');
  assert.equal(page.get('chat-text').disabled, false);
});

test('room history keeps a visible message and pixel offset across rolling retention', async () => {
  let messages = Array.from({ length:100 }, (_, index) => roomMessage(index + 1, 'message ' + (index + 1)));
  const page = fixture(gameReply, { roomReply: () => response({ ...emptyRoom, messages }) });
  const list = roomViewport(page);
  await page.settle();
  list.scrollTop = 39 * list.rowHeight + 7; // Read message 40, seven pixels into its row.
  messages = messages.slice(1).concat(roomMessage(101, 'message 101'));
  await page.refreshRoom();
  assert.equal(list.scrollTop, 38 * list.rowHeight + 7,
    'dropping an earlier message must not move the visible message or within-row offset');
  messages = Array.from({ length:100 }, (_, index) => roomMessage(index + 50, 'message ' + (index + 50)));
  await page.refreshRoom();
  assert.equal(list.scrollTop, 0, 'an evicted anchor clamps to the oldest surviving message');
  assert.equal(list.children[0].children[1].textContent, 'message 50');
});

test('room history keeps following new messages when already at the bottom', async () => {
  let messages = Array.from({ length:10 }, (_, index) => roomMessage(index + 1, 'message ' + (index + 1)));
  const page = fixture(gameReply, { roomReply: () => response({ ...emptyRoom, messages }) });
  const list = roomViewport(page);
  await page.settle();
  list.scrollTop = list.scrollHeight - list.clientHeight;
  messages = messages.concat(roomMessage(11, 'message 11'));
  await page.refreshRoom();
  assert.equal(list.scrollTop, list.scrollHeight);
  assert.equal(list.children.at(-1).children[1].textContent, 'message 11');
});

test('a superseded same-invitation document cannot send or save an unchanged shared draft', async () => {
  const storage = new Map();
  const older = fixture(gameReply, { storage });
  await older.settle();
  older.get('chat-text').value = 'shared draft';
  older.get('chat-text').handlers.input();
  const saved = storage.get('masc.play.room.draft');
  const newer = fixture(gameReply, { storage, hash:'' });
  await newer.settle();
  assert.equal(storage.get('masc.play.room.draft'), saved, 'only document authority changed');
  older.get('chat-text').value = 'stale replacement';
  older.get('chat-text').handlers.input();
  older.get('chat-send').handlers.click();
  await older.settle();
  assert.equal(older.roomRequests.some(request => request.body.action === 'say'), false);
  assert.equal(storage.get('masc.play.room.draft'), saved);
  assert.equal(older.get('chat-text').disabled, true);
});

test('a superseded document cannot acknowledge an identical restored pending draft', async () => {
  const storage = new Map();
  let finish;
  const older = fixture(gameReply, { storage, roomReply: ({ body }) => body.action === 'say'
    ? new Promise(resolve => { finish = () => resolve(response(postedRoom(body))); }) : response(emptyRoom) });
  await older.settle();
  older.get('chat-text').value = 'pending message';
  older.get('chat-send').handlers.click();
  await older.settle();
  const saved = storage.get('masc.play.room.draft');
  const newer = fixture(gameReply, { storage, hash:'' });
  await newer.settle();
  assert.equal(storage.get('masc.play.room.draft'), saved);
  finish();
  await older.settle();
  assert.equal(storage.get('masc.play.room.draft'), saved);
  assert.equal(newer.get('chat-text').value, 'pending message');
});

test('a room receipt supplies self identity while the DOS seat never responds', async () => {
  const page = fixture(request => request.url === '/api/v1/play/seat' ? new Promise(() => {}) : gameReply(request), {
    roomReply: () => response({ ...emptyRoom, viewer:'verified-viewer',
      messages:[{ ...roomMessage(1, 'my message', 'verified-viewer'), speaker:'participant' }] })
  });
  await page.settle();
  assert.match(page.get('room-messages').children[0].children[0].textContent, /^▶ verified-viewer/);
});

for (const viewer of [undefined, '', 42]) {
  test(`an unverified room viewer ${viewer} cannot supply a conversation receipt`, async () => {
    const page = fixture(gameReply, { roomReply: () => response({ ...emptyRoom, viewer, messages:[roomMessage(1, 'unverified')] }) });
    await page.settle();
    assert.equal(page.get('room-messages').children.length, 0);
    assert.match(page.get('room-status').textContent, /공용 대화를 읽지 못/);
  });
}

for (const failingKey of ['masc.play.room.draft', 'masc.play.room.clients', 'masc.play.invite']) {
  test(`rejected credentials close chat while ${failingKey} cleanup awaits retry`, async () => {
    const storage = new Map();
    let rejected = false;
    const page = fixture(gameReply, { storage, roomReply: () => response(emptyRoom, rejected ? 401 : 200) });
    await page.settle();
    page.get('chat-text').value = 'retained';
    page.get('chat-text').handlers.input();
    storage.delete = key => { if (key === failingKey) throw new Error('cleanup refused'); return Map.prototype.delete.call(storage, key); };
    rejected = true;
    await page.refreshRoom();
    assert.equal(page.get('chat-text').disabled, true);
    assert.equal(page.get('chat-send').disabled, true);
    assert.equal(page.get('leave').disabled, false, 'local cleanup remains retryable');
    const saved = storage.get('masc.play.room.draft');
    const sent = page.roomRequests.length;
    page.get('chat-text').value = 'must not persist';
    page.get('chat-text').handlers.input();
    page.get('chat-send').handlers.click();
    await page.roomChanged();
    assert.equal(page.roomRequests.length, sent);
    assert.equal(storage.get('masc.play.room.draft'), saved);
    storage.delete = key => Map.prototype.delete.call(storage, key);
    await page.get('leave').handlers.click();
    assert.equal(storage.size, 0);
    assert.equal(page.roomRequests.length, sent, 'cleanup uses no rejected bearer');
  });
}

test('disconnect preserves an active or unknown chat receipt until explicit reconciliation', async () => {
  const storage = new Map();
  let failSend;
  let aborted;
  let sends = 0;
  const page = fixture(gameReply, { storage, roomReply: ({ body }, signal) => {
    if (body.action === 'say' && ++sends === 1) {
      aborted = signal;
      return new Promise((_, reject) => { failSend = () => reject(new Error('receipt lost')); });
    }
    return response(body.action === 'say' ? postedRoom(body) : emptyRoom);
  } });
  await page.settle();
  page.get('chat-text').value = 'retain this exact receipt';
  page.get('chat-send').handlers.click();
  await page.settle();
  const saved = storage.get('masc.play.room.draft');
  await page.get('leave').handlers.click();
  assert.equal(aborted.aborted, false, 'disconnect never aborts the admitted say');
  assert.equal(storage.get('masc.play.room.draft'), saved);
  assert.equal(page.requests.some(r => r.body?.connected === false), false);
  failSend();
  await page.settle();
  await page.get('leave').handlers.click();
  assert.equal(storage.get('masc.play.room.draft'), saved, 'unknown result still prevents forgetting the receipt');
  assert.equal(page.requests.some(r => r.body?.connected === false), false);
  page.get('chat-send').handlers.click();
  await page.settle();
  const messages = page.roomRequests.filter(r => r.body.action === 'say');
  assert.deepEqual(messages[1].body, messages[0].body);
  await page.get('leave').handlers.click();
  assert.equal(storage.size, 0, 'confirmed message permits normal departure');
});

test('revocation cannot forget an earlier unknown public send receipt', async () => {
  const storage = new Map();
  let revoked = false;
  const page = fixture(request => revoked ? response({}, 401) : gameReply(request), {
    storage, roomReply: ({ body }) => {
      if (body.action === 'say') throw new Error('receipt lost');
      return response(emptyRoom);
    },
  });
  await page.settle();
  page.get('chat-text').value = 'unknown before revocation';
  page.get('chat-send').handlers.click();
  await page.settle();
  const saved = storage.get('masc.play.room.draft');
  revoked = true;
  await page.snapshotChanged();
  assert.equal(page.get('chat-send').disabled, true);
  await page.get('leave').handlers.click();
  assert.equal(storage.get('masc.play.room.draft'), saved);
  assert.equal(storage.get('masc.play.invite'), 'fixture-token');
});

test('a room event rejects an old read receipt after its replacement lands', async () => {
  let finish, reads = 0;
  const page = fixture(gameReply, { roomReply: () => {
    if (++reads === 1) return new Promise(resolve => { finish = () => resolve(response({ ...emptyRoom,
      messages:[roomMessage(1, 'stale')] })); });
    return response({ ...emptyRoom, messages:[roomMessage(2, 'current')] });
  } });
  await page.settle(); await page.roomChanged(); finish(); await page.settle();
  assert.equal(page.get('room-messages').children[0].children[1].textContent, 'current');
  assert.equal(page.roomRequests.some(r => r.body?.action === 'say'), false);
});

test('storage-blocked observers read public room history without presence writes', async () => {
  const storage = new Map();
  storage.set = () => { throw new Error('storage blocked'); };
  const page = fixture(gameReply, { storage,
    roomReply: request => {
      assert.equal(request.method, 'GET');
      assert.equal(request.body, undefined);
      return response({ ...emptyRoom, messages:[roomMessage(1, 'visible without tab storage')] });
    } });
  await page.settle();
  assert.equal(page.roomRequests.length, 1);
  assert.match(page.get('room-messages').children[0].children[1].textContent, /visible without tab storage/);
  assert.equal(page.get('chat-text').disabled, true);
  assert.equal(page.get('chat-send').disabled, true);
  await page.roomChanged();
  assert.equal(page.roomRequests.length, 2);
});

for (const status of [401, 403]) {
  test('a fresh say ' + status + ' persists its cleared receipt before retryable cleanup and reload', async () => {
    const storage = new Map();
    let failCleanup = false;
    storage.delete = key => {
      if (failCleanup && key === 'masc.play.room.draft') throw new Error('temporary cleanup failure');
      return Map.prototype.delete.call(storage, key);
    };
    const roomReply = ({ body }) => response(body.action === 'say' ? { error:'invitation revoked' } : emptyRoom,
      body.action === 'say' ? status : 200);
    const page = fixture(gameReply, { storage, roomReply });
    await page.settle();
    failCleanup = true;
    page.get('chat-text').value = 'fresh rejected send';
    page.get('chat-send').handlers.click();
    await page.settle();
    const persisted = JSON.parse(storage.get('masc.play.room.draft'));
    assert.equal(persisted.pending, null, 'terminal rejection is durable before cleanup can fail');
    assert.equal(persisted.text, 'fresh rejected send');
    assert.equal(storage.get('masc.play.invite'), 'fixture-token');
    assert.equal(page.get('chat-send').disabled, true);
    failCleanup = false;
    const reloaded = fixture(gameReply, { storage, hash:'', roomReply: () => response({ error:'revoked' }, status) });
    await reloaded.settle();
    assert.equal(storage.size, 0, 'reload is not wedged by a rejected pending receipt');
    assert.equal(reloaded.roomRequests.some(r => r.body.action === 'say'), false);
    assert.equal(page.roomRequests.filter(r => r.body.action === 'say').length, 1);
  });
}

test('terminal say receipt persistence can recover locally without retrying the rejected mutation', async () => {
  const storage = new Map();
  let denySettlement = false;
  storage.set = (key, value) => {
    if (denySettlement && key === 'masc.play.room.draft' && JSON.parse(value).pending === null)
      throw new Error('receipt write unavailable');
    return Map.prototype.set.call(storage, key, value);
  };
  const page = fixture(gameReply, { storage, roomReply: ({ body }) => {
    if (body.action === 'say') { denySettlement = true; return response({ error:'revoked' }, 401); }
    return response(emptyRoom);
  } });
  await page.settle();
  page.get('chat-text').value = 'known rejected receipt';
  page.get('chat-send').handlers.click();
  await page.settle();
  assert.equal(JSON.parse(storage.get('masc.play.room.draft')).pending.text, 'known rejected receipt');
  assert.equal(page.get('leave').disabled, false, 'local receipt recovery must remain reachable by a real click');
  denySettlement = false;
  await page.get('leave').handlers.click();
  assert.equal(storage.size, 0, 'local cleanup first retries terminal receipt persistence');
  assert.equal(page.roomRequests.filter(r => r.body.action === 'say').length, 1);
  assert.equal(page.requests.some(r => r.method === 'POST'), false, 'rejected bearer is never reused for disconnect');
});

for (const failure of ['network', 'http', 'malformed']) {
  test(`a ${failure} room observation reconnects without replaying a message`, async () => {
    let failed = false;
    const page = fixture(gameReply, { roomReply: () => {
      if (!failed) {
        failed = true;
        if (failure === 'network') throw new Error('read disconnected');
        return failure === 'http' ? response({}, 503) : response({});
      }
      return response({ ...emptyRoom, messages:[roomMessage(1, 'recovered')] });
    } });
    await page.settle();
    await page.reconnect();
    assert.equal(page.get('room-messages').children[0].children[1].textContent, 'recovered');
    assert.equal(page.roomRequests.some(r => r.body?.action === 'say'), false);
    assert.equal(page.idleTimerCount, 0);
  });
}
