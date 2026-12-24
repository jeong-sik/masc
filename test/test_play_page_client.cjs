// Run the shipped page through authenticated SSE invalidations and input.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const test = require('node:test');
const zlib = require('node:zlib');
const { createSseParser, isSseResponse } = require('../dashboard/src/lib/sse-wire.mjs');

const source = fs.readFileSync(path.join(__dirname,
  '../lib/server/server_routes_http_routes_play_page.ml'), 'utf8');
const script = source.match(/let page_script =\s*\{play\|([\s\S]*?)<\/script>/)?.[1];
assert.ok(script, 'the script served by /play exists');

// Frames are PNGs (#49804): eight-bit RGB, one filter-None row per scanline,
// the layout the server's encoder writes.
// https://www.w3.org/TR/png-3/#5PNG-file-signature
const PNG_SIGNATURE = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]);
const CRC_TABLE = Array.from({ length:256 }, (_, n) => {
  let c = n;
  for (let k = 0; k < 8; k += 1) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
  return c >>> 0;
});
const crc32 = bytes => {
  let c = 0xffffffff;
  for (const byte of bytes) c = CRC_TABLE[(c ^ byte) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
};
const pngChunk = (kind, data) => {
  const head = Buffer.alloc(8);
  head.writeUInt32BE(data.length, 0);
  head.write(kind, 4, 'latin1');
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(crc32(Buffer.concat([head.subarray(4), data])), 0);
  return Buffer.concat([head, data, crc]);
};
function pngOf(width, height, rgb) {
  const header = Buffer.alloc(13);
  header.writeUInt32BE(width, 0);
  header.writeUInt32BE(height, 4);
  header[8] = 8; header[9] = 2;
  const rows = [];
  for (let row = 0; row < height; row += 1)
    rows.push(Buffer.from([0]), Buffer.from(rgb.slice(row * width * 3, (row + 1) * width * 3)));
  return Buffer.concat([PNG_SIGNATURE, pngChunk('IHDR', header),
    pngChunk('IDAT', zlib.deflateSync(Buffer.concat(rows))), pngChunk('IEND', Buffer.alloc(0))]).toString('base64');
}
// What the browser's createImageBitmap does for the page: it decodes the
// bytes by their content, whatever the blob's type, and the pixels come out
// as RGBA. Only the page checks the answer's media type.
function decodePng(blob) {
  const bytes = Buffer.concat(blob.parts.map(part => Buffer.from(part)));
  if (!bytes.subarray(0, 8).equals(PNG_SIGNATURE)) throw new Error('not a PNG');
  let width = 0, height = 0;
  const data = [];
  for (let at = 8; at < bytes.length;) {
    const length = bytes.readUInt32BE(at);
    const kind = bytes.toString('latin1', at + 4, at + 8);
    const body = bytes.subarray(at + 8, at + 8 + length);
    if (kind === 'IHDR') { width = body.readUInt32BE(0); height = body.readUInt32BE(4); }
    if (kind === 'IDAT') data.push(body);
    at += 12 + length;
  }
  const rows = zlib.inflateSync(Buffer.concat(data));
  const pixels = [];
  for (let row = 0; row < height; row += 1)
    for (let column = 0; column < width; column += 1) {
      const at = row * (width * 3 + 1) + 1 + column * 3;
      pixels.push(rows[at], rows[at + 1], rows[at + 2], 255);
    }
  return { width, height, pixels, close() {} };
}
const RED = pngOf(1, 1, [255, 0, 0]);
const GREEN = pngOf(1, 1, [0, 255, 0]);
const BLACK = pngOf(1, 1, [0, 0, 0]);
// The frame JSON names its PNG blob; the picture comes from the screen route
// as image/png (#49804).
const SCREEN_PATH = '/api/v1/lane-addons/live/screen.png?source_kind=';
const pictureResponse = (base64, status = 200) => ({ ok: status >= 200 && status < 300, status,
  blob: async () => ({ parts: [Buffer.from(base64, 'base64')], type: status === 200 ? 'image/png' : 'application/json' }) });
const pictureOf = url => pictureResponse(url.includes('msx_capture') ? GREEN : RED);
const notPng = () => ({ ok: true, status: 200,
  blob: async () => ({ parts: [Buffer.from('not a png')], type: 'image/png' }) });
const screenNamed = name => ({ format: 'png', width: 1, height: 1, png: { uri: 'lane-png:' + name, sha256: name } });

const activity = [{ at: 1, who: 'operator', action: 'pass minsu' }];
// The seat as the server answers it: `departed` says that the holder has gone.
function seatOf({ departed = false, ...facts } = {}) {
  const answer = { name: 'minsu', connected:true, machine: true, controller: 'minsu', saves_name: 'game', ...facts };
  const turn = answer.machine === false ? null : answer.controller === null ? 'nobody'
    : answer.controller === answer.name ? 'you' : departed ? 'departed' : 'another';
  return { ...answer, turn, can_move: answer.connected === true && turn !== null && turn !== 'another' };
}
const seat = seatOf();
const roster = { participants: ['minsu', 'operator'] };
const PARTICIPANTS_PATH = '/api/v1/play/participants';
const frame = { state: 'changed', change_count: 3, incarnation: 'machine-1',
  screen: screenNamed('dos'), activity, sound: { kind: 'off' } };
const layout = { saves_name: 'game', buttons: [
  { button: 'BTN_SOUTH', label: '결정', keys: ['return'] },
] };
const response = (json, status = 200) => ({ status, json: async () => json });
const emptyRoom = { viewer:'minsu', messages:[], members:[], has_more:false, presence_seconds:60 };
const roomMessage = (id, text, who = 'keeper-a') => ({ id, text, who, at:1, speaker:'keeper', machine:'dos' });
const gameReply = ({ url }) => response(url === '/api/v1/play/seat' ? seat : url === '/api/v1/play/pad' ? layout
  : url === PARTICIPANTS_PATH ? roster : frame);

function fixture(reply, { storage = new Map(), hash = '#fixture-token', streamType = 'text/event-stream', roomReply = () => response(emptyRoom),
  sessionReply = ({ body }) => response({ ok:true, connected:body.connected }), decode = decodePng,
  screenReply = ({ url }) => pictureOf(url), audioContext = undefined } = {}) {
  const nodes = new Map();
  function element() {
    let disabled = false;
    return { textContent: '', className: '', value: '', hidden: false,
      disabledChanges: [],
      get disabled() { return disabled; },
      set disabled(value) { disabled = value; this.disabledChanges.push(value); },
      children: [], dataset: {}, handlers: {}, attributes: {},
      addEventListener(name, fn) { this.handlers[name] = fn; },
      setAttribute(name, value) { this.attributes[name] = String(value); },
      append(...nodes) {
        for (const node of nodes) node.parentElement = this;
        this.children.push(...nodes);
      },
      replaceChildren() { this.children = []; },
      get options() { return this.children; },
      getBoundingClientRect() {
        const parent = this.parentElement;
        if (!parent || !parent.rowHeight) return { top:0, bottom:0 };
        const top = parent.getBoundingClientRect().top
          + parent.children.indexOf(this) * parent.rowHeight - parent.scrollTop;
        return { top, bottom:top + parent.rowHeight };
      },
      focus() {},
    };
  }
  const get = id => {
    if (!nodes.has(id)) { const node = element(); node.id = id; nodes.set(id, node); }
    return nodes.get(id);
  };
  const padButton = element();
  padButton.dataset.button = 'BTN_SOUTH';
  get('pad').querySelectorAll = () => [padButton];
  get('pad').hidden = true;
  const rendered = [];
  let clears = 0;
  get('screen').width = 320;
  get('screen').height = 200;
  get('screen').getContext = () => ({
    drawImage: picture => rendered.push([...picture.pixels]),
    clearRect: () => { clears += 1; },
  });
  const timers = [];
  let observation = null;
  const streamReply = signal => {
    const stream = { pending:null, chunks:[new TextEncoder().encode('event: play\ndata: {"change":"snapshot"}\n\n')], closed:false };
    observation = stream;
    const finish = () => {
      stream.closed = true;
      if (stream.pending) { stream.pending({ done:true }); stream.pending = null; }
    };
    stream.close = finish;
    signal.addEventListener('abort', finish, { once:true });
    return { status:200, headers:new Headers({ 'content-type':streamType }), body:{ cancel:async () => finish(), getReader() { return {
      read() {
        if (stream.closed) return Promise.resolve({ done:true });
        if (stream.chunks.length) return Promise.resolve({ done:false, value:stream.chunks.shift() });
        return new Promise(resolve => { stream.pending = resolve; });
      },
      cancel() { finish(); return Promise.resolve(); }
    }; } } };
  };
  const sendChunk = text => {
    if (!observation || observation.closed) return;
    const value = new TextEncoder().encode(text);
    if (observation.pending) { const deliver = observation.pending; observation.pending = null; deliver({ done:false, value }); }
    else observation.chunks.push(value);
  };
  const emit = (change, fields = {}) =>
    sendChunk('event: play\ndata: ' + JSON.stringify({ change, ...fields }) + '\n\n');
  const requests = [];
  const windowHandlers = new Map();
  let reloads = 0;
  let now = 0;
  const location = { hash, pathname: '/play', search: '', reload() { reloads += 1; } };
  get('play-client').dataset.retryMs = "3000";
  const context = vm.createContext({
    createSseParser, isSseResponse,
    document: {
      getElementById: get,
      createElement: element,
      querySelectorAll: selector => {
        if (selector === '#pad button[data-button]') return [padButton];
        if (selector === '#game-controls button, #game-controls input, #game-controls select') return [padButton, get('text'), get('send-text'), get('pass-to'), get('pass')];
        return [];
      },
    },
    location,
    sessionStorage: { getItem: key => storage.get(key) ?? null, setItem: (key, value) => storage.set(key, value), removeItem: key => storage.delete(key) },
    history: { replaceState(_state, _title, url) { const at = url.indexOf('#'); location.hash = at < 0 ? '' : url.slice(at); } },
    window: { addEventListener(name, handler) { windowHandlers.set(name, handler); } },
    navigator: { getGamepads: () => [] },
    // HTTP LAN origins expose getRandomValues but not secure-context randomUUID.
    crypto: { getRandomValues: values => require('node:crypto').webcrypto.getRandomValues(values) },
    TextEncoder, TextDecoder, URLSearchParams,
    AbortController,
    AudioContext: audioContext,
    requestAnimationFrame() {},
    createImageBitmap: async blob => decode(blob),
    performance: { now: () => now },
    setTimeout: (callback, delay) => {
      const timer = { callback, delay };
      timers.push(timer);
      return timer;
    },
    clearTimeout: timer => { const index = timers.indexOf(timer); if (index >= 0) timers.splice(index, 1); },
    fetch: async (url, init) => {
      const request = { url, authorization: init.headers.Authorization, method: init.method, body: init.body && JSON.parse(init.body) };
      // Cases written for the lower layer read request.signal; keep it out of
      // deepEqual comparisons of recorded requests.
      Object.defineProperty(request, 'signal', { value: init.signal });
      requests.push(request);
      if (url.startsWith('/api/v1/play/events?')) return streamReply(init.signal);
      if (url === '/api/v1/play/room') return roomReply(request, init.signal);
      if (url === '/api/v1/play/session') return sessionReply(request);
      if (url.startsWith(SCREEN_PATH)) return screenReply(request, init.signal);
      return reply(request, init.signal);
    },
  });
  vm.runInContext(script, context);
  const settle = () => new Promise(resolve => setImmediate(resolve));
  return {
    get, padButton, rendered, settle,
    async sendChunk(text) { sendChunk(text); await settle(); },
    evaluate(code) { return vm.runInContext(code, context); },
    get streamCount() { return observation && !observation.closed ? 1 : 0; },
    get idleTimerCount() { return timers.length; },
    get allRequests() { return requests; },
    get requests() { return requests.filter(request => request.url !== '/api/v1/play/room' && !request.url.startsWith('/api/v1/play/events?')
      && !request.url.startsWith(SCREEN_PATH)); },
    get screenRequests() { return requests.filter(request => request.url.startsWith(SCREEN_PATH)); },
    get roomRequests() { return requests.filter(request => request.url === '/api/v1/play/room'); },
    async refreshRoom() { vm.runInContext('refreshRoom();', context); await settle(); },
    get reloads() { return reloads; },
    get hash() { return location.hash; },
    navigateFragment(hash) { context.location.hash = hash; windowHandlers.get('hashchange')?.(); },
    restoreFromCache() { windowHandlers.get('pageshow')?.({ persisted: true }); },
    get clears() { return clears; },
    async snapshotChanged() {
      if (timers.length) await timers.shift().callback();
      else { emit('seats'); emit('machine'); }
      await settle();
    },
    async seatsChanged() { emit('seats'); await settle(); },
    async roomChanged() { emit('room'); await settle(); },
    async keeperChanged(keeper) { emit('keeper', { keeper }); await settle(); },
    async machineChanged(elapsed = 5000) {
      now += elapsed;
      if (timers.length) {
        const timer = timers.shift();
        await timer.callback();
      } else emit('machine');
      await settle();
    },
    async breakObservation() { observation.close(); await settle(); },
    async reconnect() {
      assert.equal(timers.length, 1, 'a failed transport owns one reconnect');
      await timers.shift().callback(); await settle();
    },

  };
}

test('a spectator can speak with several Keepers without moving another controller', async () => {
  const messages = [roomMessage(1, 'ready'), roomMessage(2, 'watching', 'keeper-b')];
  const page = fixture(request => request.url === '/api/v1/play/seat'
    ? response(seatOf({ controller:'operator' })) : gameReply(request), {
    roomReply: ({ body }) => {
      if (body.action === 'say') messages.push(roomMessage(3, body.text, 'minsu'));
      return response({ ...emptyRoom, messages, members:[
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
      return response({ ...emptyRoom, messages:[roomMessage(1, body.text, 'minsu')] });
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

test('an edited next draft cannot replace the unconfirmed public message after reload', async () => {
  const storage = new Map();
  const sends = [];
  const roomReply = ({ body }) => {
    if (body.action === 'say') {
      sends.push(body);
      if (sends.length === 1) throw new Error('first outcome unknown');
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
    return response(emptyRoom);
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
    ? new Promise(resolve => { finish = () => resolve(response(emptyRoom)); }) : response(emptyRoom) });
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
  assert.match(page.get('turn').textContent, /연결을 끊었어요/);
  page.navigateFragment('#fixture-token');
  assert.equal(page.reloads, 1, 'the disconnected tab can reopen its original invitation');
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
    ? new Promise(resolve => { acknowledge = () => resolve(response(emptyRoom)); }) : response(emptyRoom) });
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
    return response({ ...emptyRoom, messages:[roomMessage(1, body.text)] });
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
      finishSend = () => resolve(response({ ...emptyRoom, messages:[roomMessage(1, body.text)] }));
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
    ? new Promise(resolve => { finishRead = () => resolve(response(emptyRoom)); }) : response(emptyRoom) });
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

function roomViewport(page) {
  const list = page.get('room-messages');
  list.rowHeight = 20;
  list.clientHeight = 60;
  list.scrollTop = 0;
  list.getBoundingClientRect = () => ({ top:100, bottom:160 });
  Object.defineProperty(list, 'scrollHeight', { get:() => list.children.length * list.rowHeight });
  return list;
}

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

test('game input works on an HTTP origin without crypto.randomUUID', async () => {
  const storage = new Map();
  let acknowledge;
  const page = fixture(request => request.method === 'POST'
    ? new Promise(resolve => { acknowledge = () => resolve(response({ ok:true })); })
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
  const page = fixture(({ url, method }) => {
    if (url === '/api/v1/play/seat') return ++seatReads <= 2
      ? response({}, 503) : response(seat);
    if (url === '/api/v1/play/pad') return response(layout);
    if (method === 'POST') return response({ ok: true });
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
    body: { button: 'BTN_SOUTH', saves_name: 'game' },
  });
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
    assert.match(page.get('status').textContent, /화면을 읽지 못했어요/);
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

test('a failed seat request after an input retries while the activity feed is unchanged', async () => {
  let afterInput = false;
  let failSeat = false;
  const page = fixture(({ url, method }) => {
    if (method === 'POST') { afterInput = true; failSeat = true; return response({ ok: true }); }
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
  assert.match(page.get('status').textContent, /자리 정보를 읽지 못했어요/);
  assert.doesNotMatch(page.get('status').textContent, /보내지 못했어요/);
  await page.snapshotChanged();
  assert.equal(page.get('turn').textContent, 'operator 님 차례예요');
  assert.equal(page.get('status').textContent, '');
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
  assert.match(page.get('turn').textContent, /켜진 게임이 없어요/);
  assert.match(page.get('status').textContent, /켜진 게임이 없어요/);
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
  assert.match(page.get('turn').textContent, /켜진 게임이 없어요/);
  assert.match(page.get('status').textContent, /자리 정보를 읽지 못했어요/);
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
  assert.equal(page.get('turn').textContent, 'operator 님 차례예요');
  assert.match(page.get('activity').children[0].textContent, /pass operator/);
  assert.match(page.get('status').textContent, /화면을 읽지 못했어요/);
  assert.equal(page.rendered.length, 1);
});

test('choosing a handoff discovers an invite added while the machine stays idle', async () => {
  let invited = false;
  const page = fixture(({ url, method }) => {
    if (url === '/api/v1/play/seat') return response(seat);
    if (url === PARTICIPANTS_PATH) return response(invited
      ? { participants: [...roster.participants, 'newplayer'] } : roster);
    if (url === '/api/v1/play/pad') return response(layout);
    if (method === 'POST') return response({ ok: true });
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
  assert.match(page.get('turn').textContent, /초대가 끝났거나 회수됐어요/);
  page.padButton.handlers.click();
  page.get('pass-to').handlers.focus?.();
  await page.settle();
  assert.equal(page.requests.some(request => request.method === 'POST'), false);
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
  assert.equal(page.get('turn').textContent, 'operator 님 차례예요');
  assert.equal(page.get('pass').disabled, true, 'another player holds the controller');
  defer = false;
  await page.snapshotChanged();
  assert.equal(page.get('turn').textContent, 'operator 님 차례예요');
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
  const page = fixture(({ url, method }) => {
    if (url === '/api/v1/play/seat') return response(unreadable
      ? seatOf({ controller: null, saves_name: null, controller_error: 'DOS save unreadable' })
      : seatOf({ controller: 'operator' }));
    if (url === '/api/v1/play/pad') return response(layout);
    if (method === 'POST') return response({ ok: true });
    return response(url.includes('since=') ? { ...frame, state: 'unchanged' } : frame);
  });
  await page.settle();
  assert.equal(page.get('turn').textContent, 'operator 님 차례예요');
  unreadable = true;
  page.get('pass-to').handlers.focus();
  await page.settle();
  assert.match(page.get('turn').textContent, /조종권을 확인하지 못했어요/);
  assert.doesNotMatch(page.get('turn').textContent, /비어 있어요/);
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
  assert.equal(page.get('turn').textContent, 'operator 님 차례예요');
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
    const page = fixture(({ url, method }) => {
      if (url === '/api/v1/play/seat') return unreadable ? fail() : response(seat);
      if (url === '/api/v1/play/pad') return response(layout);
      if (method === 'POST') return response({ ok: true });
      return response(url.includes('since=') ? { ...frame, state: 'unchanged' } : frame);
    });
    await page.settle();
    assert.equal(page.padButton.disabled, false);
    unreadable = true;
    page.get('pass-to').handlers.focus();
    await page.settle();
    assert.match(page.get('turn').textContent, /조종권을 확인하지 못했어요/);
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

const normalReply = ({ url, method }) => response(method === 'POST' ? { ok: true }
  : url === '/api/v1/play/seat' ? seat
  : url === '/api/v1/play/pad' ? layout : url === PARTICIPANTS_PATH ? roster : frame);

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
  complete(response({ ok: true }));
  await page.settle();
  assert.equal(page.get('text').value, '456');
  assert.equal(page.requests.filter(request => request.method === 'POST').length, 1);
});

for (const [turn, controller, can_move, says] of [
  ['nobody', null, true, /비어 있어요/],
  ['you', 'minsu', true, /내 차례/],
  ['departed', 'operator', true, /떠났어요/],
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
  assert.match(page.get('turn').textContent, /떠났어요/);
  page.padButton.handlers.click();
  await page.settle();
  assert.equal(page.requests.filter(request => request.method === 'POST').length, 1);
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
  assert.match(page.get('turn').textContent, /연결을 끊었어요/);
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
      return new Promise(resolve => { finishMove = () => { holder = 'minsu'; resolve(response({ ok: true })); }; });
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
  assert.match(page.get('status').textContent, /입력을 보내지 않았어요/);
});

for (const [name, reply] of [
  ['success', response({ ok: true })],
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

test('an old acknowledgement cannot remove a different operation marker', async () => {
  const storage = new Map();
  let acknowledge;
  const page = fixture(request => request.method === 'POST'
    ? new Promise(resolve => { acknowledge = () => resolve(response({ ok: true })); }) : normalReply(request), { storage });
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
  assert.match(page.get('status').textContent, /지우지 못했어요/);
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

test('explicit reconnect retries transient refusals while the machine stays idle', async () => {
  let connected = false, attempts = 0;
  const page = fixture(request => request.url === '/api/v1/play/seat'
    ? response(seatOf({ connected, controller:null })) : normalReply(request), {
    sessionReply: ({ body }) => {
      if (++attempts < 3) return response({ ok:false, error:'participation unavailable' }, 503);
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
  });
}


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
    ? new Promise(resolve => { finish = () => resolve(response(emptyRoom)); }) : response(emptyRoom) });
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

test('the default spectator renders DOS before a stalled initial seat response', async () => {
  const page = fixture(request => request.url === '/api/v1/play/seat'
    ? new Promise(() => {}) : gameReply(request));
  await page.settle();
  assert.deepEqual(page.rendered[0], [255, 0, 0, 255]);
  assert.equal(page.padButton.disabled, true);
});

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
    return response(emptyRoom);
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

for (const status of [401, 403]) {
  test(`storage-blocked observation ends on terminal authentication ${status}`, async () => {
    const storage = new Map([['masc.play.invite', 'unread-identity']]);
    storage.get = () => { throw new Error('storage blocked'); };
    const page = fixture(() => response({}, status), { storage });
    await page.settle();
    assert.match(page.get('turn').textContent, /초대가 끝났거나 회수됐어요/);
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
    assert.match(page.get('turn').textContent, /연결을 끊었어요/);
    assert.equal(page.padButton.disabled, true, 'late projection cannot revive ended controls');
    assert.equal(storage.size, 0);
  });
}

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
  assert.match(page.get('turn').textContent, /켜진 게임이 없어요/);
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

test('seat authority keeps its own cadence while the live frame request never answers', async () => {
  let current = seat;
  const page = fixture(request => {
    if (request.url.startsWith('/api/v1/lane-addons/live')) return new Promise(() => {});
    if (request.url === '/api/v1/play/seat') return response(current);
    if (request.url === '/api/v1/play/pad') return response(layout);
    return response({ ok: true });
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

test('live activity from a queued input does not drop the next queued key', async () => {
  let holdSeat = false, liveActivity = activity, finishFirst;
  const page = fixture(request => {
    if (request.url === '/api/v1/play/seat') return holdSeat ? new Promise(() => {}) : response(seat);
    if (request.method === 'POST' && request.url === '/api/v1/play/pad' && finishFirst === undefined)
      return new Promise(resolve => { finishFirst = () => resolve(response({ ok: true })); });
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
  const page = fixture(({ url, method }) => {
    if (url === PARTICIPANTS_PATH) return response(roster);
    if (url === '/api/v1/play/seat') {
      seatReads += 1;
      return seatReads === 3 ? heldSeat
        : response(seatReads > 3 ? seatOf({ controller: 'operator' }) : seat);
    }
    if (url === '/api/v1/play/pad') return response(layout);
    if (method === 'POST') return response({ ok: true });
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
  assert.equal(page.get('turn').textContent, 'operator 님 차례예요', 'old seat cannot restore stale control');
});


for (const replacement of ['no_machine then new program', 'new incarnation with the same program']) {
  test('an old pad response cannot restore controls after ' + replacement, async () => {
    let phase = 'A';
    let padReads = 0;
    let releaseOld;
    let oldRequest;
    const oldPad = new Promise(resolve => { releaseOld = resolve; });
    const newProgram = replacement === 'no_machine then new program' ? 'program-B' : seat.saves_name;
    const newLayout = { saves_name: newProgram,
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
    assert.equal(page.get('turn').textContent, 'operator 님 차례예요');
    const observed = seatReads;
    assert.ok(observed > 3, 'replacement requested its own authority before old GET settled');
    await page.snapshotChanged();
    assert.equal(seatReads, observed + 1, 'new owner keeps periodic authority refresh enabled');
    releaseOld(replacement === 'eject then replacement' ? response({}, 401) : response(seat));
    await page.settle();
    assert.equal(page.get('turn').textContent, 'operator 님 차례예요', 'late A cannot restore control');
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
  assert.equal(page.get('turn').textContent, 'operator 님 차례예요');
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
  assert.equal(page.get('turn').textContent, '지금 켜진 게임이 없어요.');
  assert.equal(page.get('pad').hidden, true);
  assert.equal(page.padButton.disabled, true);
  assert.equal(page.requests.some(r => r.url === '/api/v1/play/pad'), false);
  await page.machineChanged(300);
  assert.equal(reads, 2, 'repeated absent observations do not constantly retire current authority');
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
  assert.equal(page.get('turn').textContent, 'operator 님 차례예요');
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

test('two queued distinct keys survive the first write while its projection read can stall', async () => {
  let completeFirst, holdProjection = false;
  const presses = [];
  const page = fixture(request => {
    if (request.url === '/api/v1/play/seat' && holdProjection) return new Promise(() => {});
    if (request.method === 'POST' && request.url === '/api/v1/dos/press') {
      presses.push(request.body.keys[0]);
      if (presses.length === 1) return new Promise(resolve => {
        completeFirst = () => { holdProjection = true; resolve(response({ ok:true })); };
      });
      return response({ ok:true });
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
      return response({ ok:true });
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

// Like fetch, a stalled request settles only when its signal aborts.
const stall = signal => new Promise((_, reject) =>
  signal.addEventListener('abort', () => reject(signal.reason), { once: true }));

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
    if (request.method === 'POST') return response({ ok: true });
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

test('a seat that reports a new program retires the stalled pad read before live does', async () => {
  let program = seat.saves_name;
  const pads = [];
  const newLayout = { saves_name: 'program-B', buttons: [{ ...layout.buttons[0], label: 'new-layout' }] };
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
    if (request.method === 'POST') return response({ ok: true });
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
test('MSX departed observation does not advertise participation', async () => {
  const f=fixture(({url}) => gameReply({ url }));
  await f.settle();
  f.evaluate("viewMachine='msx'; connected=false; renderTurn()");
  assert.match(f.get('turn').textContent,/끊겨/);
  assert.doesNotMatch(f.get('turn').textContent,/참여할 수/);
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

for (const [name, reply] of [
  ['success', response({ ok: true })],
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

// Web Audio as far as the page uses it. A context starts suspended, as a
// browser makes one outside a gesture, and runs once resumed.
function fakeAudio() {
  const made = [];
  class FakeAudioContext {
    constructor() {
      this.state = 'suspended'; this.onstatechange = null; this.destination = {};
      this.buffers = []; this.played = []; this.resumes = 0;
      made.push(this);
    }
    resume() { this.resumes += 1; this.state = 'running'; this.onstatechange?.(); return Promise.resolve(); }
    close() { this.state = 'closed'; return Promise.resolve(); }
    createBuffer(channels, length, rate) {
      const data = new Float32Array(length);
      const buffer = { channels, length, rate, getChannelData: () => data };
      this.buffers.push(buffer);
      return buffer;
    }
    createBufferSource() {
      const node = { started: 0, connect() {}, start() { node.started += 1; }, stop() {} };
      this.played.push(node);
      return node;
    }
  }
  return { made, FakeAudioContext };
}

// A mono 16-bit PCM WAV file of a square wave, as the DOS worker writes one.
function toneWav(samples) {
  const bytes = Buffer.alloc(44 + samples * 2);
  bytes.write('RIFF', 0, 'latin1'); bytes.writeUInt32LE(36 + samples * 2, 4); bytes.write('WAVE', 8, 'latin1');
  bytes.write('fmt ', 12, 'latin1'); bytes.writeUInt32LE(16, 16); bytes.writeUInt16LE(1, 20); bytes.writeUInt16LE(1, 22);
  bytes.writeUInt32LE(49716, 24); bytes.writeUInt32LE(49716 * 2, 28); bytes.writeUInt16LE(2, 32); bytes.writeUInt16LE(16, 34);
  bytes.write('data', 36, 'latin1'); bytes.writeUInt32LE(samples * 2, 40);
  for (let i = 0; i < samples; i += 1) bytes.writeInt16LE(Math.floor(i / 25) % 2 === 0 ? 8000 : -8000, 44 + i * 2);
  return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.length);
}

const SOUND_PATH = '/api/v1/lane-addons/live/sound.wav?';

test('sound stays off until its button, and then the next move plays its clip', async () => {
  const { made, FakeAudioContext } = fakeAudio();
  const sha256 = 'a'.repeat(64);
  const clip = count => ({ kind: 'clip', origin: 0, first_sample: count * 100, samples: 100, rate: 49716,
    wav: { uri: 'lane-wav:' + sha256, sha256 } });
  let count = 3;
  const clips = [];
  const page = fixture(request => {
    if (request.url.startsWith(SOUND_PATH)) {
      clips.push(request.url);
      return { ok: true, status: 200, headers: new Headers({ 'content-type': 'audio/wav' }),
        arrayBuffer: async () => toneWav(100) };
    }
    if (request.url.startsWith('/api/v1/lane-addons/live?'))
      return response(request.url.includes('since=' + count + '&') ? { ...frame, state: 'unchanged', change_count: count }
        : { ...frame, change_count: count, sound: clip(count) });
    return gameReply(request);
  }, { audioContext: FakeAudioContext });
  await page.settle();
  assert.equal(page.rendered.length, 1, 'the first move is drawn');
  // A click on the screen and a key are moves, not a request for sound.
  page.get('screen-wrap').handlers.click();
  page.get('screen-wrap').handlers.keydown({ key: 'ArrowUp', repeat: false, preventDefault() {} });
  await page.settle();
  assert.equal(made.length, 0, 'no AudioContext before the button');
  assert.equal(clips.length, 0, 'no clip read before the button');

  page.get('sound-toggle').handlers.click();
  assert.equal(made.length, 1, 'the click makes the context');
  assert.equal(made[0].resumes, 1, 'and resumes it inside the click');
  assert.equal(page.get('sound-toggle').textContent, '소리 끄기', 'the button names what the next click does');
  await page.settle();
  assert.equal(page.get('sound-resume').hidden, true, 'a running context needs no resume');

  count = 4;
  await page.machineChanged();
  await page.settle();
  assert.deepEqual(clips, [SOUND_PATH + 'source_kind=dos_capture&incarnation=machine-1&change_count=4']);
  assert.deepEqual(made[0].buffers.map(({ channels, length, rate }) => [channels, length, rate]), [[1, 100, 49716]]);
  assert.equal(made[0].played[0].started, 1, 'the clip plays');
});

test('a newer move without a clip cuts the clip still on its way', async () => {
  const { made, FakeAudioContext } = fakeAudio();
  const sha256 = 'a'.repeat(64);
  const range = count => ({ origin: 0, first_sample: count * 100, samples: 100, rate: 49716 });
  let count = 3;
  const held = [];
  const page = fixture(request => {
    if (request.url.startsWith(SOUND_PATH))
      return new Promise(resolve => held.push(() => resolve({ ok: true, status: 200,
        headers: new Headers({ 'content-type': 'audio/wav' }), arrayBuffer: async () => toneWav(100) })));
    if (request.url.startsWith('/api/v1/lane-addons/live?'))
      return response(request.url.includes('since=' + count + '&') ? { ...frame, state: 'unchanged', change_count: count }
        : { ...frame, change_count: count, sound: count === 5 ? { kind: 'silent', ...range(count) }
          : { kind: 'clip', ...range(count), wav: { uri: 'lane-wav:' + sha256, sha256 } } });
    return gameReply(request);
  }, { audioContext: FakeAudioContext });
  await page.settle();
  page.get('sound-toggle').handlers.click();
  await page.settle();
  count = 4;
  await page.machineChanged();
  await page.settle();
  assert.equal(held.length, 1, 'the clip of move 4 is on its way');
  count = 5;
  await page.machineChanged();
  await page.settle();
  held.shift()();
  await page.settle();
  assert.equal(made[0].played.length, 0, 'move 5 made no sound, so move 4 does not sound under it');
});
