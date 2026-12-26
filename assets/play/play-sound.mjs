// Sound (RFC "The DOS and MSX viewers play the sound each move made", 5.5).
// It starts off: no AudioContext and no clip read. Only the sound button's
// click makes and resumes the context. A browser starts audio only inside a
// user gesture, and a click on the screen or a key is a move, not a request
// for sound.

const WAV_HEADER_BYTES = 44;
const WAV_FMT_CHUNK_BYTES = 16;
const WAV_FORMAT_PCM = 1;
const WAV_MONO = 1;
const WAV_BITS_PER_SAMPLE = 16;
const WAV_BYTES_PER_SAMPLE = WAV_BITS_PER_SAMPLE / 8;
// A signed 16-bit sample over this lands in [-1, 1), Web Audio's range.
const INT16_FULL_SCALE = 32768;
const SHA256_HEX = /^[0-9a-f]{64}$/;
const SOUND_FAILED = '소리를 받지 못했습니다.';
const SOUND_UNREADABLE = '소리 정보를 읽지 못했습니다.';
const SOUND_UNSUPPORTED = '이 브라우저에서는 소리를 낼 수 없습니다.';

function hasExactly(record, keys) {
  const names = Object.keys(record).sort();
  return names.length === keys.length && names.every((name, index) => name === keys[index]);
}
function isCount(value) { return Number.isSafeInteger(value) && value >= 0; }
const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value);

// machine_live.sound is exactly off, silent with its range, or clip with its
// range and WAV. Any other shape, a missing sound included, is null, and the
// page says so.
function soundKind(sound) {
  if (!isRecord(sound)) return null;
  const ranged = () => isCount(sound.origin) && isCount(sound.first_sample) && isCount(sound.samples)
    && isCount(sound.rate) && sound.rate > 0;
  const rangeKeys = ['first_sample', 'kind', 'origin', 'rate', 'samples'];
  switch (sound.kind) {
    case 'off': return hasExactly(sound, ['kind']) ? 'off' : null;
    case 'silent': return hasExactly(sound, rangeKeys) && ranged() ? 'silent' : null;
    case 'clip': {
      const wav = sound.wav;
      return hasExactly(sound, [...rangeKeys, 'wav'].sort()) && ranged() && sound.samples > 0
        && isRecord(wav) && hasExactly(wav, ['sha256', 'uri']) && typeof wav.sha256 === 'string'
        && SHA256_HEX.test(wav.sha256) && wav.uri === 'lane-wav:' + wav.sha256 ? 'clip' : null;
    }
    default: return null;
  }
}

// The 44-byte header is read here rather than by decodeAudioData, which
// resamples to the context's rate: the clip keeps its own rate and sample
// count. Only mono 16-bit PCM whose sizes match the file is read.
function readWav(bytes) {
  if (bytes.byteLength < WAV_HEADER_BYTES) return null;
  const view = new DataView(bytes);
  const tag = at => String.fromCharCode(view.getUint8(at), view.getUint8(at + 1), view.getUint8(at + 2), view.getUint8(at + 3));
  const u16 = at => view.getUint16(at, true);
  const u32 = at => view.getUint32(at, true);
  const data = bytes.byteLength - WAV_HEADER_BYTES;
  const rate = u32(24);
  if (tag(0) !== 'RIFF' || tag(8) !== 'WAVE' || tag(12) !== 'fmt ' || tag(36) !== 'data'
      || u32(4) !== bytes.byteLength - 8 || u32(40) !== data
      || u32(16) !== WAV_FMT_CHUNK_BYTES || u16(20) !== WAV_FORMAT_PCM || u16(22) !== WAV_MONO
      || u16(34) !== WAV_BITS_PER_SAMPLE || u16(32) !== WAV_MONO * WAV_BYTES_PER_SAMPLE
      || rate === 0 || u32(28) !== rate * WAV_MONO * WAV_BYTES_PER_SAMPLE
      || data % WAV_BYTES_PER_SAMPLE !== 0) return null;
  return { rate, samples: data / WAV_BYTES_PER_SAMPLE, pcm: new DataView(bytes, WAV_HEADER_BYTES, data) };
}

// [toggle], [resume] and [status] are the page's sound controls. [closed]
// says whether the page has ended, and [fetchClip] asks the server for a clip.
export function createClipPlayer({ toggle, resume, status, closed, fetchClip }) {
  let audio = null;
  let clipNode = null;
  let clipTurn = 0;
  let clipRead = null;
  let clipMark = null;

  function setSoundStatus(text) { status.textContent = text; }

  function followAudio(context) {
    if (audio === context) resume.hidden = context.state === 'running';
  }

  function stopClip() {
    clipTurn += 1;
    if (clipRead) clipRead.abort();
    clipRead = null;
    if (clipNode) clipNode.stop();
    clipNode = null;
  }

  function soundOff() {
    stopClip();
    const context = audio;
    audio = null;
    clipMark = null;
    toggle.textContent = '소리 켜기';
    resume.hidden = true;
    setSoundStatus('');
    if (context) { context.onstatechange = null; context.close().catch(() => {}); }
  }

  toggle.addEventListener('click', () => {
    if (closed()) return;
    if (audio) { soundOff(); return; }
    let context;
    try { context = new AudioContext(); }
    catch (_) { setSoundStatus(SOUND_UNSUPPORTED); return; }
    audio = context;
    context.onstatechange = () => followAudio(context);
    // The label names what the next click does: a pressed state on a fixed
    // label showed no change, and a second click turned the sound off again.
    toggle.textContent = '소리 끄기';
    setSoundStatus('');
    context.resume().then(() => followAudio(context), () => followAudio(context));
  });

  // A context the browser stopped is resumed only from this click.
  resume.addEventListener('click', () => {
    const context = audio;
    if (context) context.resume().then(() => followAudio(context), () => followAudio(context));
  });

  // The newest clip plays and stops the one before; an older read that ends
  // later is dropped. Two answers leave nothing to play and nothing to report:
  // 409 means the machine moved on and a newer frame is on its way, and 404
  // means the mark's latest observation kept no sound (a re-observed tail can
  // be silent). A mark already asked for is not asked again, so a frame read
  // twice does not play twice.
  function playClip(watched, live, signal) {
    const context = audio;
    const key = watched + '#' + live.incarnation + '#' + live.change_count;
    if (!context || context.state !== 'running' || clipMark === key) return;
    clipMark = key;
    if (clipRead) clipRead.abort();
    const turn = ++clipTurn;
    const reading = new AbortController();
    clipRead = reading;
    const stop = () => reading.abort();
    signal.addEventListener('abort', stop, { once:true });
    const newest = () => turn === clipTurn && audio === context;
    const query = new URLSearchParams({ source_kind: watched + '_capture',
      incarnation: live.incarnation, change_count: String(live.change_count) });
    fetchClip(query, reading.signal)
      .then(async response => {
        if (!newest() || response.status === 409 || response.status === 404) return;
        const clip = response.ok && response.headers.get('content-type') === 'audio/wav'
          ? readWav(await response.arrayBuffer()) : null;
        if (!newest()) return;
        clipRead = null;
        if (clip === null) { setSoundStatus(SOUND_FAILED); return; }
        if (clip.samples === 0) return;
        const buffer = context.createBuffer(1, clip.samples, clip.rate);
        const channel = buffer.getChannelData(0);
        for (let index = 0; index < clip.samples; index += 1)
          channel[index] = clip.pcm.getInt16(index * WAV_BYTES_PER_SAMPLE, true) / INT16_FULL_SCALE;
        const node = context.createBufferSource();
        node.buffer = buffer;
        node.connect(context.destination);
        if (clipNode) clipNode.stop();
        clipNode = node;
        node.onended = () => { if (clipNode === node) clipNode = null; };
        node.start();
      })
      .catch(() => { if (newest() && !reading.signal.aborted) setSoundStatus(SOUND_FAILED); })
      .finally(() => signal.removeEventListener('abort', stop));
  }

  // A newer frame without a clip cuts the clip before it, so only the newest
  // move sounds. A note about one frame's sound gives way to the next frame's.
  function followFrame(watched, live, signal) {
    const sound = soundKind(live.sound);
    const note = status.textContent;
    setSoundStatus(sound === null ? SOUND_UNREADABLE : note === SOUND_UNSUPPORTED ? note : '');
    if (sound === 'clip') playClip(watched, live, signal);
    else stopClip();
  }

  return { off: soundOff, stop: stopClip, followFrame };
}
