// @vitest-environment jsdom
import { expect, it, onTestFinished, vi } from 'vitest'
import { importMidiSource, midiSourceFromTracks, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { describePerformance } from '../../../../tools/alphatex/studio-performance.mjs'
import { passageMidi } from '../../../../tools/alphatex/studio-web/composition-audition.mjs'
import { comparisonPanel } from '../../../../tools/alphatex/studio-web/song-comparison.mjs'

const note = (tick, pitch) => ({ tick, pitch, duration: 120 })
const source = {
  song: { id: 'editing', revision: 'version-1', ppq: 480 },
  track: { id: 'melody', channel: 0, notes: [note(0, 60), note(240, 64), note(480, 68)] },
  range: { startTick: 0, endTick: 480 }, selectionKey: 'written-1', busy: false,
}

function piece(id, pitch, step) {
  const played = [pitch, pitch + 4, pitch + 4 + step].flatMap((key, index) => [
    { tick: index * 240, kind: 'channel', bytes: [0x90, key, 90] },
    { tick: index * 240 + 120, kind: 'channel', bytes: [0x80, key, 0] },
  ])
  const midi = midiSourceFromTracks([[...played, { tick: 720, kind: 'meta', type: 0x2f, data: [] }]], { ppq: 480 })
  return { id, title: 'Study', kind: 'midi', midi, parts: [], ...describePerformance({ kind: 'midi' }, midi) }
}

function setup() {
  const host = document.createElement('section')
  document.body.append(host)
  const works = [piece('forward', 66, 2), piece('back', 54, -1), piece('unused', 57, 0)]
  const projects = [
    { ...source.song, title: 'Now', kind: 'gp' }, { id: 'wave', title: 'Recording', kind: 'audio' },
    ...works.map(({ id, title, kind }) => ({ id, title, kind })),
    { id: 'failed', title: 'Sketch', kind: 'gp' }, { id: 'native', title: 'Native.json', kind: 'native' },
  ]
  const actions = {
    list: vi.fn(async () => ({ projects })),
    open: vi.fn(async id => {
      if (id === 'failed') throw new Error('file unreadable')
      if (id === 'native') return { ...works[0], id }
      return works.find(work => work.id === id)
    }),
    comparisonSource: vi.fn(state => state),
    compareHere: vi.fn(), stopSample: vi.fn(), ask: vi.fn(),
    compareThere: vi.fn((song, passage) => passageMidi(song, song,
      { startTick: passage.firstTick, lastAttackTick: passage.lastTick, endTick: passage.endTick }, [passage.trackId])),
  }
  const evidence = vi.fn()
  const update = comparisonPanel(host, actions, evidence)
  update(source)
  onTestFinished(() => { update(null); host.remove() })
  const items = key => [...host.querySelectorAll('[data-compare="' + key + '"]')]
  const get = key => items(key)[0]
  function select(id) {
    get('reference').value = id
    get('reference').dispatchEvent(new Event('change'))
  }
  const add = id => { select(id); get('add').click() }
  return { actions, get, items, evidence, works, update, select, add, projects }
}

it('opens only explicitly picked works in order, isolates errors and auditions just the selected result', async () => {
  const { get, actions, items, add, evidence, works, select } = setup()
  expect(actions.list).not.toHaveBeenCalled()
  await get('list').onclick()
  const options = Array.from(get('reference').options)
  expect(options.map(o => o.value)).not.toContain('editing')
  expect(options.map(o => o.value)).not.toContain('wave')
  for (const id of ['forward', 'back']) expect(options.find(o => o.value === id).text).toContain(id)
  add('back')
  add('failed')
  select('unused')
  expect(get('start').disabled).toBe(true)
  add('forward')
  expect(items('remove').map(b => b.dataset.project)).toEqual(['back', 'failed', 'forward'])
  expect(actions.open).not.toHaveBeenCalled()
  expect(actions.comparisonSource).not.toHaveBeenCalled()
  await get('start').onclick()
  expect(actions.open.mock.calls.map(([id]) => id)).toEqual(['back', 'failed', 'forward'])
  expect(actions.comparisonSource).toHaveBeenCalledOnce()
  expect(evidence).toHaveBeenLastCalledWith({ lastPitch: 64, intervals: [-1, 2] })
  expect(get('matches').textContent).toContain('Sketch')
  expect(get('matches').textContent).toContain('file unreadable')
  expect(items('choose').map(b => b.dataset.project)).toEqual(['back', 'forward'])
  const [back, forward] = items('choose')
  expect(back.getAttribute('aria-pressed')).toBe('true')
  forward.click()
  expect(actions.compareThere).not.toHaveBeenCalled()
  expect(forward.getAttribute('aria-pressed')).toBe('true')
  get('here').click()
  expect(actions.compareHere).toHaveBeenCalledOnce()
  get('there').click()
  expect(actions.compareThere.mock.calls[0][0]).toBe(works[0])
  const bytes = await actions.compareThere.mock.results[0].value
  const notes = midiSourcePattern(importMidiSource(bytes)).notes
  expect(notes.map(n => [n.start, n.pitch])).toEqual([[0, 66], [240, 70]])
  actions.stopSample.mockClear()
  back.click()
  expect(actions.stopSample).toHaveBeenCalledOnce()
  expect(actions.compareThere).toHaveBeenCalledOnce()
  get('there').click()
  expect(actions.compareThere.mock.calls[1][0]).toBe(works[1])
  await actions.compareThere.mock.results[1].value
  get('stop').click()
  expect(actions.stopSample).toHaveBeenCalledTimes(2)
  get('remove').click()
  expect(evidence).toHaveBeenLastCalledWith(null)
  expect(get('there').hidden).toBe(true)
  expect(items('choose')).toHaveLength(0)
  forward.click()
  get('there').click()
  expect(actions.compareThere).toHaveBeenCalledTimes(2)
  get('clear').click()
  expect(get('start').disabled).toBe(true)
  expect(actions.ask).not.toHaveBeenCalled()
})

it('keeps the chosen order across passages, aborts old reads and releases choices when a different work opens', async () => {
  const { get, items, actions, add, evidence, update, works } = setup()
  const ids = () => items('remove').map(button => button.dataset.project)
  await get('list').onclick()
  add('back')
  add('forward')
  const pending = Promise.withResolvers()
  actions.open.mockReturnValueOnce(pending.promise)
  const reading = get('start').onclick()
  const signal = actions.open.mock.lastCall[1]
  update(null, source.song.id)
  expect(signal.aborted).toBe(true)
  expect(get('start').disabled).toBe(true)
  expect(get('there').hidden).toBe(true)
  pending.resolve(works[1])
  await reading
  const next = { ...source, track: { ...source.track, id: 'other' }, range: { startTick: 240, endTick: 720 } }
  update(next)
  expect(ids()).toEqual(['back', 'forward'])
  expect(get('start').disabled).toBe(false)
  expect(items('choose')).toHaveLength(0)
  expect(actions.open).toHaveBeenCalledOnce()
  await get('start').onclick()
  expect(actions.open.mock.calls.map(([id]) => id)).toEqual(['back', 'back', 'forward'])
  expect(actions.comparisonSource).toHaveBeenLastCalledWith(next)
  expect(get('there').hidden).toBe(false)
  update(null, source.song.id)
  expect(actions.stopSample).toHaveBeenCalledOnce()
  expect(evidence).toHaveBeenLastCalledWith(null)
  expect(items('choose')).toHaveLength(0)
  update(null, 'copy')
  expect(ids()).toHaveLength(0)
  expect(get('reference').options).toHaveLength(0)
  update(source)
  expect(get('start').disabled).toBe(true)
  expect(actions.list).toHaveBeenCalledOnce()
})

it('stops at the outstanding read, restarts, and ignores a late response from the old run', async () => {
  const { get, actions, add, evidence, works, items } = setup()
  await get('list').onclick()
  add('forward')
  add('back')
  const pending = Promise.withResolvers()
  actions.open.mockReturnValueOnce(pending.promise)
  const first = get('start').onclick()
  expect(actions.open).toHaveBeenCalledOnce()
  expect(get('start').disabled).toBe(true)
  expect(get('cancel').hidden).toBe(false)
  const signal = actions.open.mock.calls[0][1]
  get('cancel').click()
  expect(signal.aborted).toBe(true)
  expect(get('start').disabled).toBe(false)
  expect(evidence).toHaveBeenLastCalledWith(null)
  items('remove')[0].click()
  await get('start').onclick()
  expect(evidence).toHaveBeenLastCalledWith({ lastPitch: 64, intervals: [-1] })
  pending.resolve(works[0])
  await first
  expect(actions.open.mock.calls.map(([id]) => id)).toEqual(['forward', 'back'])
  expect(get('cancel').hidden).toBe(true)
  expect(evidence).toHaveBeenLastCalledWith({ lastPitch: 64, intervals: [-1] })
  get('there').click()
  expect(actions.compareThere.mock.calls[0][0]).toBe(works[1])
  await actions.compareThere.mock.results[0].value
})

it('cancels outdated library and comparison requests on changes to the source or reference', async () => {
  const { get, actions, update, select, evidence, works, projects } = setup()
  const lateList = Promise.withResolvers()
  actions.list.mockReturnValueOnce(lateList.promise)
  const initial = get('list').onclick()
  update({ ...source, song: { ...source.song, id: 'other' } })
  expect(actions.list.mock.calls[0][0].aborted).toBe(true)
  lateList.resolve({ projects })
  await initial
  expect(get('reference').hidden).toBe(true)
  update(source)
  for (const change of [
    () => update({ ...source, song: { ...source.song, revision: 'version-2' } }),
    () => update({ ...source, track: { ...source.track, id: 'different' } }),
    () => update({ ...source, selectionKey: 'written-2' }),
    () => update({ ...source, range: { ...source.range, startTick: 240 } }),
    () => select('back'),
    () => update(null),
  ]) {
    await get('list').onclick()
    select('forward')
    const pending = Promise.withResolvers()
    actions.open.mockReturnValueOnce(pending.promise)
    const work = get('start').onclick()
    const signal = actions.open.mock.lastCall[1]
    change()
    expect(signal.aborted).toBe(true)
    pending.resolve(works[0])
    await work
    expect(evidence).toHaveBeenLastCalledWith(null)
    expect(get('here').hidden).toBe(true)
    expect(get('there').disabled).toBe(true)
    update(source)
  }
  expect(actions.compareThere).not.toHaveBeenCalled()
})

it('checks the performed source before opening one work and rejects a reply for a different ID', async () => {
  const { get, actions, select, works, evidence } = setup()
  await get('list').onclick()
  select('native')
  actions.comparisonSource.mockReturnValueOnce({ ...source, range: { ...source.range, endTick: 240 } })
  await get('start').onclick()
  expect(actions.open).not.toHaveBeenCalled()
  expect(evidence).toHaveBeenLastCalledWith(null)
  actions.open.mockResolvedValueOnce(works[1])
  await get('start').onclick()
  expect(get('there').disabled).toBe(true)
  expect(evidence).toHaveBeenLastCalledWith({ lastPitch: 64, intervals: [] })
  actions.comparisonSource.mockReturnValueOnce({ ...source,
    track: { ...source.track, notes: [note(0, 30), note(240, 34), note(480, 39)] } })
  await get('start').onclick()
  expect(get('there').hidden).toBe(false)
  expect(evidence).toHaveBeenLastCalledWith({ lastPitch: 34, intervals: [2] })
  select('back')
  expect(get('there').hidden).toBe(true)
  expect(evidence).toHaveBeenLastCalledWith(null)
})

it('keeps the result across display updates but stops listening when the same range is edited', async () => {
  const { get, actions, update, select, evidence } = setup()
  const editor = { ...source, range: { ...source.range } }
  update(editor)
  await get('list').onclick()
  select('forward')
  await get('start').onclick()
  get('here').click()
  update({ ...editor, tick: 120 })
  expect(get('there').hidden).toBe(false)
  expect(actions.stopSample).not.toHaveBeenCalled()
  editor.range.endTick = 720
  update(editor)
  expect(actions.stopSample).toHaveBeenCalledOnce()
  expect(get('there').hidden).toBe(true)
  expect(evidence).toHaveBeenLastCalledWith(null)
})
