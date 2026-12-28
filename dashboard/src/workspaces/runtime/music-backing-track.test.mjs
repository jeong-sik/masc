import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { mountStudio } from '../../../../tools/alphatex/studio-web/studio.mjs'
import { backingTrack } from '../../../../tools/alphatex/studio-web/backing-track.mjs'
import { midiSourceFromTracks } from '../../../../tools/alphatex/midi-source.mjs'
import { describePerformance } from '../../../../tools/alphatex/studio-performance.mjs'

const audio = (channels = 1) => ({
  length: 80, numberOfChannels: channels, sampleRate: 10,
  getChannelData: i => new Float32Array(80).fill((i + 1) / 4),
})
let close, decode
beforeEach(() => {
  decode = vi.fn(async () => audio())
  vi.stubGlobal('OfflineAudioContext', class { decodeAudioData(bytes) { return decode(bytes) } })
  vi.stubGlobal('Option', function (text, value) {
    const item = document.createElement('option')
    item.text = text
    item.value = value
    return item
  })
})
afterEach(() => {
  close?.()
  close = undefined
  document.body.replaceChildren()
  vi.unstubAllGlobals()
})

function controls(host) {
  const ui = key => host.querySelector('[data-el=' + key + ']')
  const field = key => host.querySelector('[data-backing=' + key + ']')
  ui('backing').open = true
  const load = (name = 'study.wav', read = async () => new ArrayBuffer(4)) => {
    const input = field('file')
    Object.defineProperty(input, 'files', { configurable: true, value: [{ name, arrayBuffer: read }] })
    return input.onchange()
  }
  const mark = (bar, seconds) => {
    field('bar').value = bar
    field('seconds').value = seconds
    field('apply').form.requestSubmit()
  }
  return { ui, field, load, mark, error: ui('backing').querySelector('[role=alert]') }
}

async function editor() {
  const midi = midiSourceFromTracks([[
    { tick: 0, kind: 'channel', bytes: [0x90, 60, 80] },
    { tick: 240, kind: 'channel', bytes: [0x80, 60, 0] },
    { tick: 5760, kind: 'meta', type: 0x2f, data: [] },
  ]], { ppq: 480 })
  const projects = ['first', 'second'].map(id => ({
    id, revision: 'r1', kind: 'midi', title: id, parts: [], midi, ...describePerformance({ kind: 'midi' }, midi),
  }))
  const command = vi.fn(async request => {
    if (request.op === 'list') return { projects }
    if (request.op === 'open') return projects.find(item => item.id === request.id)
    throw new Error('unexpected request ' + request.op)
  })
  const host = document.createElement('main')
  document.body.append(host)
  const tracks = [], gains = [], changes = [], remember = vi.fn()
  let playback
  close = mountStudio(host, {
    project: projects[0].id, signal: new AbortController().signal, command,
    remember, recall() {}, recordDiagnostic: async () => {},
    createPlayer(listener) {
      let playing = false, heard = null
      return {
        play(make, wish) {
          playing = true
          playback = { make, wish, place(tick, seconds) { heard = seconds; listener.place(tick) } }
          listener.began()
        },
        get backingTime() { return heard },
        setBacking(value) { tracks.push(value) },
        setBackingVolume(value) { gains.push(value) },
        change(make, wish) { if (playing) changes.push({ make, wish }) },
        stop() { playing = false; heard = null },
        move() {}, close() {},
      }
    },
  })
  await vi.waitFor(() => expect(host.querySelector('[data-el=document]').hidden).toBe(false))
  return { ...controls(host), command, remember, tracks, gains, changes, output: () => playback }
}

it('links only local playback, follows the heard cursor and leaves both MIDI and project state alone', async () => {
  const { ui, field, load, mark, tracks, gains, changes, command, remember, output } = await editor()
  const requests = command.mock.calls.length
  ui('play').click()
  const midi = (await output().make()).slice()
  const file = new ArrayBuffer(12)
  decode.mockResolvedValueOnce(audio(2))
  await load('<img src=x>.wav', async () => file)
  expect(decode).toHaveBeenCalledWith(file)
  expect(field('name').querySelector('img')).toBeNull()
  expect(tracks[0].clip.channels.map(ch => ch[0])).toEqual([0.25, 0.5])
  expect(gains).toEqual([0.65])
  mark(1, -0.25)
  output().place(2100, 2)
  expect(field('cursor').getAttribute('visibility')).toBe('visible')
  expect(Number(field('cursor').getAttribute('x1'))).toBe(160)
  field('current').click()
  expect(field('bar').valueAsNumber).toBe(2)
  field('wave').getBoundingClientRect = () => ({ left: 50, width: 400 })
  field('wave').dispatchEvent(new MouseEvent('click', { clientX: 200 }))
  expect(field('seconds').valueAsNumber).toBe(3)
  field('apply').form.requestSubmit()
  expect(tracks.at(-1)).toEqual({ clip: tracks[0].clip, points: [{ tick: 0, seconds: -0.25 }, { tick: 1920, seconds: 3 }] })
  expect(tracks.at(-1).clip).toBe(tracks[0].clip)
  expect(changes).toHaveLength(3)
  expect(changes.at(-1).wish).toEqual(output().wish)
  expect(await changes.at(-1).make()).toEqual(midi)
  field('mute').click()
  field('volume').value = '23'
  field('volume').dispatchEvent(new Event('input'))
  field('mute').click()
  expect(gains.slice(1)).toEqual([0, 0, 0.23])
  expect(changes).toHaveLength(3)
  ui('play').click()
  expect(field('cursor').getAttribute('visibility')).toBe('hidden')
  expect(ui('save').disabled).toBe(true)
  expect(command.mock.calls).toHaveLength(requests)
  close()
  close = undefined
  expect(tracks.at(-1)).toBeNull()
  expect(remember.mock.calls.at(-1)).toEqual(['first', { viewport: expect.any(Object) }, false])
  expect(JSON.stringify(remember.mock.calls)).not.toContain('<img src=x>')
})

it('adds, corrects and removes a point at the transport without replacing the first sync point', async () => {
  const { ui, field, load, mark, tracks, output, error } = await editor()
  ui('play').click()
  decode.mockResolvedValueOnce(audio(2))
  await load('timing.wav')
  mark(1, -0.1)
  output().place(960, 1.2)
  field('here').click()
  expect(field('bar').valueAsNumber).toBe(1)
  expect(field('percent').valueAsNumber).toBe(50)
  mark(1, 1.2)
  const read = () => tracks.at(-1).points.map(point => [point.tick, point.seconds])
  expect(read()).toEqual([[0, -0.1], [960, 1.2]])
  field('percent').value = '25'
  mark(1, 0.5)
  expect(read()).toEqual([[0, -0.1], [480, 0.5], [960, 1.2]])
  const list = field('list')
  list.querySelectorAll('div')[2].querySelector('button').click()
  expect(field('percent').valueAsNumber).toBe(50)
  mark(1, 1.1)
  const valid = tracks.at(-1)
  expect(read()).toEqual([[0, -0.1], [480, 0.5], [960, 1.1]])
  for (const percent of ['', '-1', '100', '25.001']) {
    field('percent').value = percent
    mark(1, 0.8)
    expect(error.textContent).not.toBe('')
    expect(tracks.at(-1)).toBe(valid)
  }
  list.querySelector('[aria-label="1마디 25% 동기화점 삭제"]').click()
  expect(read()).toEqual([[0, -0.1], [960, 1.1]])
  field('undo').click()
  expect(read()).toEqual([[0, -0.1], [480, 0.5], [960, 1.1]])
  field('redo').click()
  expect(read()).toEqual([[0, -0.1], [960, 1.1]])
  field('current').click()
  expect(field('percent').valueAsNumber).toBe(0)
  expect(list.querySelectorAll('[aria-label]')).toHaveLength(1)
})

it('keeps the last valid attachment on invalid edits and unsupported, unreadable or corrupt replacements', async () => {
  const { tracks, field, load, mark, error } = await editor()
  await load()
  mark(3, 5)
  mark(2, 3)
  const attached = tracks.at(-1)
  expect(attached.points).toEqual([{ tick: 0, seconds: 0 }, { tick: 1920, seconds: 3 }, { tick: 3840, seconds: 5 }])
  for (const [bar, seconds] of [[1, 8], [1, 3], [2, -1], [2, 5], [2.5, 1], [3, 9], [4, 6], [2, '']]) {
    mark(bar, seconds)
    expect(error.textContent).not.toBe('')
    expect(tracks.at(-1)).toBe(attached)
  }
  decode.mockResolvedValueOnce(audio(6)).mockRejectedValueOnce(new Error('broken'))
  await load('6-channel')
  expect(tracks.at(-1)).toBe(attached)
  await load('broken')
  expect(tracks.at(-1)).toBe(attached)
  await load('gone', async () => { throw new Error('path to private file') })
  expect(error.textContent).not.toContain('private file')
  expect(tracks.at(-1)).toBe(attached)
  field('list').querySelector('[aria-label="2마디 동기화점 삭제"]').click()
  expect(tracks.at(-1).points).toEqual([attached.points[0], attached.points[2]])
  field('reset').click()
  expect(tracks.at(-1).points).toEqual([{ tick: 0, seconds: 0 }])
  field('remove').click()
  expect(tracks.at(-1)).toBeNull()
})

it.each(['replace', 'remove', 'switch', 'close'])('discards a late decode after %s', async action => {
  const { tracks, field, load, ui } = await editor()
  await load()
  let finish
  decode.mockImplementationOnce(() => new Promise(resolve => { finish = resolve }))
  const late = load('late')
  await vi.waitFor(() => expect(finish).toBeTypeOf('function'))
  if (action === 'replace') await load('new')
  if (action === 'remove') field('remove').click()
  if (action === 'switch') {
    ui('library').value = 'second'
    ui('library').dispatchEvent(new Event('change'))
    await vi.waitFor(() => expect(tracks.at(-1)).toBeNull())
  }
  if (action === 'close') { close(); close = undefined }
  const chosen = tracks.at(-1)
  finish(audio(2))
  await late
  expect(tracks).toHaveLength(2)
  expect(tracks.at(-1)).toBe(chosen)
  if (action === 'replace') expect(chosen.clip.channels).toHaveLength(1)
  else expect(chosen).toBeNull()
})

function clockEditor(clock) {
  const host = document.createElement('div')
  host.innerHTML = '<div class="ms-loop"><button></button></div>'
  document.body.append(host)
  const tracks = []
  const player = { setBacking(value) { tracks.push(value) }, setBackingVolume() {}, backingTime: null }
  const panel = backingTrack({ loop: host.querySelector('button') }, { player, adjust() {}, state: () => clock, fail: vi.fn() })
  close = panel.destroy
  panel.project('one')
  return { ...controls(host), tracks, panel }
}

it('stores the exact cursor fraction for a triplet even after changing its file time', async () => {
  const measures = vi.fn(points => points)
  const { load, field, mark, panel } = clockEditor({
    timing: { bars: [{ index: 0, tick: 0, end: 1920 }] }, tick: 640, maxTick: 1920, measures,
  })
  await load()
  field('here').click()
  const points = () => measures.mock.calls.at(-1)[0]
  mark(1, 1.25)
  expect(points()).toEqual([{ bar: 1, seconds: 0 }, { bar: 1, position: 1 / 3, seconds: 1.25 }])
  mark(1, 1.3)
  expect(points()).toEqual([{ bar: 1, seconds: 0 }, { bar: 1, position: 1 / 3, seconds: 1.3 }])
  field('percent').value = '50'
  mark(1, 2)
  expect(points()[2]).toEqual({ bar: 1, position: 0.5, seconds: 2 })
  expect(panel.mix().source.points.map(point => point.tick)).toEqual([0, 640, 960])
})

it('distinguishes repeated GP bars and suspends an invalid alignment until the score or points are repaired', async () => {
  const clock = {
    timing: { bars: [{ index: 0, tick: 0, end: 120 }, { index: 1, tick: 120, end: 2040 }, { index: 1, tick: 2040, end: 3960 }] },
    tick: 2210, maxTick: 3960,
  }
  const { load, field, mark, error, tracks, panel } = clockEditor(clock)
  expect(panel.mix()).toBeNull()
  await load()
  field('current').click()
  expect(field('bar').valueAsNumber).toBe(3)
  mark(3, 2.5)
  expect(tracks.at(-1).points[1]).toEqual({ tick: 2040, seconds: 2.5 })
  const saved = panel.mix()
  expect(saved.source).toEqual(tracks.at(-1))
  expect(saved.volume).toBe(0.65)
  field('mute').click()
  expect(panel.mix()).toBeNull()
  field('mute').click()
  panel.project('one')
  panel.position()
  expect(tracks).toHaveLength(2)
  clock.timing = { ppq: 480, meters: [{ tick: 0, numerator: 3, denominator: 4 }] }
  panel.position()
  expect(tracks.at(-1).points[1]).toEqual({ tick: 2880, seconds: 2.5 })
  expect(saved.source.points[1].tick).toBe(2040)
  expect(panel.mix().source.points[1].tick).toBe(2880)
  clock.maxTick = 2880
  panel.position()
  expect(tracks.at(-1)).toBeNull()
  expect(panel.mix()).toBeNull()
  expect(field('saveSettings').disabled).toBe(true)
  expect(error.textContent).not.toBe('')
  field('reset').click()
  expect(tracks.at(-1)).toEqual({ clip: tracks[0].clip, points: [{ tick: 0, seconds: 0 }] })
  expect(panel.mix().source).toEqual(tracks.at(-1))
  expect(field('saveSettings').disabled).toBe(false)
  expect(error.textContent).toBe('')
})

it('applies tuning, pan and trim and keeps later live volume through undo and redo', async () => {
  const { ui, field, tracks, load, gains, changes, mark, error, command } = await editor()
  const requests = command.mock.calls.length
  ui('play').click()
  await load()
  const clip = tracks.at(-1).clip
  const sound = field('sound')
  field('mode').value = 'elastic'
  field('mode').dispatchEvent(new Event('change'))
  expect(field('semitones').disabled).toBe(false)
  field('semitones').value = '-2'
  field('cents').value = '12'
  field('pan').value = '25'
  field('inSeconds').value = '0.5'
  field('outSeconds').value = '6'
  sound.requestSubmit()
  const settings = { mode: 'elastic', cents: -188, pan: 0.25, inSeconds: 0.5, outSeconds: 6 }
  expect(tracks.at(-1).settings).toEqual(settings)
  expect(tracks.at(-1).clip).toBe(clip)
  const tuned = tracks.at(-1)
  field('inSeconds').value = '6'
  sound.requestSubmit()
  expect(tracks.at(-1)).toBe(tuned)
  expect(error.textContent).not.toBe('')
  mark(2, 1.5)
  field('volume').value = '47'
  field('volume').dispatchEvent(new Event('input'))
  field('undo').click()
  expect(tracks.at(-1).points).toHaveLength(1)
  expect(tracks.at(-1).settings).toEqual(settings)
  field('undo').click()
  expect(tracks.at(-1).settings).toBeUndefined()
  expect(field('cents').disabled).toBe(true)
  field('redo').click()
  expect(tracks.at(-1).settings).toEqual(settings)
  expect(field('volume').valueAsNumber).toBe(47)
  expect(gains.at(-1)).toBe(0.47)
  field('solo').click()
  expect(tracks.at(-1).solo).toBe(true)
  field('mute').click()
  expect(tracks.at(-1).solo).toBeUndefined()
  expect(gains.at(-1)).toBe(0)
  field('solo').click()
  expect(gains.at(-1)).toBe(0.47)
  const beforeDetach = changes.length
  field('remove').click()
  expect(tracks.at(-1)).toBeNull()
  expect(changes.length).toBe(beforeDetach + 1)
  expect(command.mock.calls).toHaveLength(requests)
  expect(ui('save').disabled).toBe(true)
})

it('restores a settings file atomically and ignores late reads after changing the recording', async () => {
  const { field, tracks, gains, load, error } = await editor()
  await load()
  const first = tracks.at(-1).clip
  const { originalSound, encodeAlignment } = await import('../../../../tools/alphatex/studio-web/backing-sound.mjs')
  const clock = { timing: { ppq: 480, meters: [{ tick: 0, numerator: 4, denominator: 4 }] }, maxTick: 5760 }
  const sound = { ...originalSound(8), mode: 'elastic', cents: 23, pan: -0.7 }
  const markers = [{ bar: 1, seconds: -0.1 }, { bar: 3, seconds: 6 }]
  const file = encodeAlignment({ clip: first, markers, settings: sound }, clock, 31, true)
  const read = text => {
    const input = field('settingsFile')
    Object.defineProperty(input, 'files', { configurable: true, value: [{ text }] })
    return input.onchange()
  }
  await read(() => file.text())
  const valid = tracks.at(-1)
  expect(valid.clip).toBe(first)
  expect(valid.points).toEqual([{ tick: 0, seconds: -0.1 }, { tick: 3840, seconds: 6 }])
  expect(valid.settings).toMatchObject({ cents: 23, pan: -0.7 })
  expect(gains.at(-1)).toBe(0)
  expect(field('volume').value).toBe('31')
  await read(async () => JSON.stringify({ ...JSON.parse(await file.text()), frames: 90 }))
  expect(error.textContent).not.toBe('')
  expect(tracks.at(-1)).toBe(valid)
  field('undo').click()
  expect(tracks.at(-1).points).toHaveLength(1)
  expect(gains.at(-1)).toBe(0.65)
  field('redo').click()
  expect(tracks.at(-1).points).toEqual(valid.points)
  let complete
  const pending = read(() => new Promise(resolve => { complete = resolve }))
  await load('replacement.wav')
  const next = tracks.at(-1)
  complete(await file.text())
  await pending
  expect(tracks.at(-1)).toBe(next)
  expect(next.settings).toBeUndefined()
  expect(next.points).toHaveLength(1)
  expect(field('undo').disabled).toBe(true)
})

it('drops an offline filter result when the recording or project changes during rendering', async () => {
  const { tracks, load, field } = await editor()
  await load()
  let finish
  const output = { connect() {}, start() {} }
  vi.stubGlobal('OfflineAudioContext', class {
    decodeAudioData(bytes) { return decode(bytes) }
    createBufferSource() { return output }
    createBuffer() { return { copyToChannel() {} } }
    createBiquadFilter() { return { connect() {}, frequency: {}, gain: {}, Q: {} } }
    startRendering() { return new Promise(resolve => { finish = resolve }) }
  })
  field('filter').value = 'cutBass'
  const task = field('sound').onsubmit(new Event('submit'))
  expect(finish).toBeTypeOf('function')
  await load('fresh.wav')
  const latest = tracks.at(-1)
  finish(audio())
  await task
  expect(tracks.at(-1)).toBe(latest)
  expect(field('filter').value).toBe('dry')
  expect(field('undo').disabled).toBe(true)
})
