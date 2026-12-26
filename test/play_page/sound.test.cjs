// The sound button and the clip of the newest move.
const assert = require('node:assert/strict');
const test = require('node:test');
const { frame, response, gameReply, fixture } = require('./fixture.cjs');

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
