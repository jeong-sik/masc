// The page the server ships, run against a stand-in browser and server.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const zlib = require('node:zlib');

// The build joins the page's parts into this file (lib/server/dune), so the
// test runs from the build tree. A vm script takes no `export`.
const script = fs.readFileSync(path.join(__dirname, '../../lib/server/play-client.mjs'), 'utf8')
  .replace(/^export /gm, '');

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

// The frame JSON names its PNG blob; the picture comes from the screen route
// as image/png (#49804).
const SCREEN_PATH = '/api/v1/lane-addons/live/screen.png?source_kind=';

const pictureResponse = (base64, status = 200) => ({ ok: status >= 200 && status < 300, status,
  blob: async () => ({ parts: [Buffer.from(base64, 'base64')], type: status === 200 ? 'image/png' : 'application/json' }) });

const pictureOf = url => pictureResponse(url.includes('msx_capture') ? GREEN : RED);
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

const layout = { saves_name: 'game', revision:'a'.repeat(64), buttons: [
  { button: 'BTN_SOUTH', label: '결정', keys: ['return'] },
] };

const response = (json, status = 200) => ({ status, json: async () => json });
const emptyRoom = { viewer:'minsu', messages:[], members:[], has_more:false, presence_seconds:60 };

function postedRoom({ client_id, message_id, text, machine }, id = 1) {
  const who = emptyRoom.viewer;
  return { ...emptyRoom, posted:{ client_id, message_id, text, machine, who, row_id:id },
    messages:[{ id, who, text, machine, at:1, speaker:'participant' }] };
}

const gameReply = ({ url }) => response(url === '/api/v1/play/seat' ? seat : url === '/api/v1/play/pad' ? layout
  : url === PARTICIPANTS_PATH ? roster : frame);

function fixture(reply, { storage = new Map(), hash = '#fixture-token', streamType = 'text/event-stream', roomReply = ({ body }) => response(body?.action === 'say' ? postedRoom(body) : emptyRoom),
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

function moveAnswer(url, body) {
  if (url === '/api/v1/dos/pass') return { ok:true, data:{ controller:body.to ?? null } };
  assert.ok(['/api/v1/dos/type', '/api/v1/dos/press', '/api/v1/play/pad'].includes(url));
  const keys_pressed = url === '/api/v1/dos/type' ? Buffer.byteLength(body.text)
    : url === '/api/v1/dos/press' ? body.keys.length : layout.buttons[0].keys.length;
  return { ok:true, revision:body.expected_revision, data:{ keys_pressed, saves_name:body.saves_name ?? 'game', unsaved:[], autosave:{ saved:true } } };
}

const normalReply = ({ url, method, body }) => response(method === 'POST' ? moveAnswer(url, body)
  : url === '/api/v1/play/seat' ? seat
  : url === '/api/v1/play/pad' ? layout : url === PARTICIPANTS_PATH ? roster : frame);

// Like fetch, a stalled request settles only when its signal aborts.
const stall = signal => new Promise((_, reject) =>
  signal.addEventListener('abort', () => reject(signal.reason), { once: true }));

module.exports = {
  pngOf, decodePng, RED, SCREEN_PATH, pictureResponse, pictureOf, screenNamed, activity, seatOf, seat,
  roster, PARTICIPANTS_PATH, frame, layout, response, emptyRoom, postedRoom, gameReply, fixture, normalReply, stall,
};
