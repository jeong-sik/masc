import { afterEach, expect, it, vi } from 'vitest'
import { mountStudio } from '../../../../tools/alphatex/studio-web/studio.mjs'
import { midiSourceFromTracks } from '../../../../tools/alphatex/midi-source.mjs'
import { describePerformance } from '../../../../tools/alphatex/studio-performance.mjs'

let close
afterEach(() => {
  close?.()
  close = undefined
  document.body.replaceChildren()
  vi.unstubAllGlobals()
})

async function editor() {
  vi.stubGlobal('Option', function (text, value) {
    const item = document.createElement('option')
    item.text = text
    item.value = value
    return item
  })
  const midi = midiSourceFromTracks([[
    { tick: 0, kind: 'channel', bytes: [0x90, 60, 80] },
    { tick: 240, kind: 'channel', bytes: [0x80, 60, 0] },
    { tick: 3840, kind: 'meta', type: 0x2f, data: [] },
  ]], { ppq: 480 })
  const song = { id: 'study', revision: 'r1', kind: 'midi', title: 'Study', parts: [], midi,
    ...describePerformance({ kind: 'midi' }, midi) }
  const calls = []
  let playback
  const host = document.createElement('main')
  document.body.append(host)
  const command = vi.fn(async request => {
    if (request.op === 'list') return { projects: [song] }
    if (request.op === 'open') return song
    throw new Error('unexpected operation ' + request.op)
  })
  close = mountStudio(host, {
    project: song.id, signal: new AbortController().signal, command,
    remember() {}, recall() {}, recordDiagnostic: async () => {},
    createPlayer(listener) {
      let playing = false
      return {
        play(_make, wish, tick) {
          playback = listener
          playing = true
          calls.push({ kind: 'play', tick, wish })
          listener.began()
        },
        change(_make, wish) { if (playing) calls.push({ kind: 'change', wish }) },
        move(_make, wish, tick) { if (playing) calls.push({ kind: 'seek', tick, wish }) },
        stop() { playing = false },
        close() {},
      }
    },
  })
  const ui = key => host.querySelector('[data-el=' + key + ']')
  const practice = key => host.querySelector('[data-practice=' + key + ']')
  const submit = (key, fields) => {
    ui('practice').open = true
    for (const [name, value] of Object.entries(fields)) practice(name).value = value
    practice(key).form.requestSubmit()
  }
  await vi.waitFor(() => {
    expect(ui('document').hidden).toBe(false)
    expect(ui('document').hasAttribute('aria-busy')).toBe(false)
  })
  return { ui, practice, calls, submit, command, output: () => playback }
}

it('keeps the next loop count but skips the opening count on resume', async () => {
  const { ui, practice, calls, output } = await editor()
  ui('countIn').click()
  practice('countBetween').click()
  ui('play').click()
  expect(calls.at(-1).wish).toMatchObject({ countIn: true, repeat: null })
  expect(calls.at(-1).wish.countBetween).toBeUndefined()
  ui('loop').click()
  const repeat = { startTick: 0, endTick: 1920 }
  expect(calls.at(-1)).toMatchObject({ kind: 'change', wish: { countBetween: true, repeat } })
  output().place(480)
  ui('play').click()
  ui('play').click()
  expect(calls.at(-1)).toMatchObject({
    kind: 'play', tick: 480, wish: { countIn: false, countBetween: true, repeat },
  })
  ui('play').click()
  ui('seek').value = '960'
  ui('seek').dispatchEvent(new Event('input'))
  ui('play').click()
  expect(calls.at(-1)).toMatchObject({ kind: 'play', tick: 960, wish: { countIn: true, countBetween: true } })
  practice('countBetween').click()
  expect(calls.at(-1).wish.countBetween).toBeUndefined()
  ui('stop').click()
  ui('play').click()
  expect(calls.at(-1)).toMatchObject({ kind: 'play', tick: 0, wish: { countIn: true, repeat } })
})

it('starts from the selected bar, preserves progress across live controls and restores the manual speed', async () => {
  const { ui, practice, calls, submit, command, output } = await editor()
  submit('apply', { rate: 83 })
  ui('countIn').click()
  submit('run', { from: 72, target: 93, step: 10, times: 3 })
  const wish = { speed: 72, metronome: false, countIn: true, repeat: { startTick: 0, endTick: 1920 },
    practice: { target: 93, step: 10, repetitions: 3 } }
  expect(calls.at(-1)).toEqual({ kind: 'play', tick: 0, wish })
  output().practice({ speed: 82, pass: 2 })
  expect(Number(ui('speed').value)).toBe(0.82)
  ui('metronome').click()
  expect(calls.at(-1)).toEqual({ kind: 'change', wish: { ...wish, metronome: true } })
  ui('stop').click()
  output().practice({ speed: 93, pass: 1 })
  expect(Number(ui('speed').value)).toBe(0.72)
  ui('play').click()
  expect(calls.at(-1)).toEqual({ kind: 'play', tick: 0, wish: { ...wish, metronome: true } })
  practice('cancel').click()
  expect(calls.at(-1)).toEqual({ kind: 'change', wish: {
    speed: 83, repeat: wish.repeat, countIn: true, metronome: true,
  } })
  expect(ui('save').disabled).toBe(true)
  expect(command.mock.calls.some(([request]) => request.op === 'save')).toBe(false)
})

it('keeps the active A–B range and ends the trainer if that range changes or a preset is chosen', async () => {
  const { ui, calls, submit } = await editor()
  ui('loopA').value = '1'
  ui('loopB').value = '3'
  ui('loop').click()
  submit('run', { from: 98, target: 63, step: 7, times: 2 })
  expect(calls.at(-1)).toMatchObject({ kind: 'play', tick: 480, wish: {
    speed: 98, repeat: { startTick: 480, endTick: 1440 }, practice: { target: 63, step: 7, repetitions: 2 },
  } })
  ui('loopB').value = '4'
  ui('loopB').dispatchEvent(new Event('change'))
  expect(calls.at(-1).wish).toEqual({
    speed: 100, repeat: { startTick: 480, endTick: 1920 }, countIn: false, metronome: false,
  })
  submit('run', {})
  ui('speed').value = '.8'
  ui('speed').dispatchEvent(new Event('change'))
  expect(calls.at(-1).wish).toEqual({
    speed: 80, repeat: { startTick: 480, endTick: 1920 }, countIn: false, metronome: false,
  })
})

it('switches between fast playback and fixed BPM without changing the stored tempo or losing the prior setting', async () => {
  const { ui, practice, calls, submit } = await editor()
  const original = ui('meter').textContent
  submit('apply', { rate: 275 })
  ui('play').click()
  expect(calls.at(-1).wish.speed).toBe(275)
  submit('fix', { bpm: 134 })
  const fixed = { speed: 100, fixedBpm: 134, countIn: false, repeat: null, metronome: false }
  expect(calls.at(-1)).toEqual({ kind: 'change', wish: fixed })
  const before = calls.at(-1)
  submit('apply', { rate: 301 })
  submit('fix', { bpm: 9 })
  expect(calls.at(-1)).toBe(before)
  submit('run', { from: 55, target: 83 })
  expect(calls.at(-1).wish.fixedBpm).toBeUndefined()
  practice('cancel').click()
  expect(calls.at(-1).wish).toEqual({ ...fixed, repeat: { startTick: 0, endTick: 1920 } })
  ui('speed').value = '1'
  ui('speed').dispatchEvent(new Event('change'))
  expect(calls.at(-1).wish.fixedBpm).toBeUndefined()
  expect(ui('meter').textContent).toBe(original)
  expect(ui('save').disabled).toBe(true)
})

it('leaves playback intact after a rejected input and allows another start after a load failure', async () => {
  const { ui, practice, calls, submit, output } = await editor()
  ui('play').click()
  const before = calls.at(-1)
  submit('apply', { rate: 0 })
  for (const fields of [{ from: 80, target: 80 }, { target: 87, step: 0 }, { step: 7, times: 1.5 }]) {
    submit('run', fields)
    expect(calls.at(-1)).toBe(before)
    expect(ui('play').dataset.mode).toBe('playing')
    expect(practice('cancel').disabled).toBe(true)
  }
  submit('run', { times: 1 })
  output().failed(new Error('no instrument'), false)
  expect(ui('play').dataset.mode).toBe('idle')
  expect(ui('message').textContent).toContain('no instrument')
  submit('run', {})
  expect(calls.at(-1)).toMatchObject({ kind: 'play', tick: 0, wish: {
    speed: 80, practice: { target: 87, step: 7, repetitions: 1 },
  } })
})
