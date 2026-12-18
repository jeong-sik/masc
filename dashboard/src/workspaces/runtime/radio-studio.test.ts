import { expect, it, vi } from 'vitest'
import { parseStudio, updateStudio, type StudioState, type StudioTurn } from './radio-studio'
import { mixdown, planMix, renderMix, selectedSpeech, selectRecording } from './radio-studio-mix'
import type { RadioVoiceSession, RadioVoices } from './radio-voices'
import type { StationSettings } from './radio-station-settings'

const port = { role: 'field', label: '공연장', installed: true, output: 'addon:odd-fm/odd-fm.out.studio-field' }
const first: StudioTurn = {
  role: 'field', id: 1, actor: 'producer', decision: 'speak', text: '어땠어요?', next_role: 'listen', backchannel: null,
}
const second: StudioTurn = {
  role: 'listen', id: 2, actor: 'guest', decision: 'speak', text: '저는 신났어요.', next_role: null,
  backchannel: { text: '와.', at_ms: 1 },
}
const active: StudioState = {
  review: { mode: 'direct' }, reviews: [], before_review: null,
  revision: 'd'.repeat(64), studio_id: 'e'.repeat(64), topic: '공연장', handoff: true,
  pending: { role: 'field', task: 'contribute', delivery_id: 'f'.repeat(64), state: 'pending' },
  ports: [port], next_after_role: 'field', turns: [second], before: 2,
}

it('keeps history and role cursors independent of delivery, and discards old pages at handoff', () => {
  const catalog = updateStudio(active, { action: 'status', after_role: 'field' }, {
    ...active, ports: [{ ...port, role: 'listen', output: 'another-jack' }], next_after_role: null,
  })
  const more = updateStudio(catalog, { action: 'status', before: 2 }, {
    ...active, before: null, turns: [first], pending: { ...active.pending, state: 'retained' },
  })
  expect(more.pending?.state).toBe('retained')
  const poll = updateStudio(more, { action: 'status' }, { ...active, pending: { ...active.pending, state: 'failed' } })
  expect(poll).toMatchObject({ pending: { state: 'failed' }, before: null, turns: [first, second], next_after_role: null })
  expect(poll.ports.map(row => row.role)).toEqual(['field', 'listen'])
  const another = { ...active, revision: 'a'.repeat(64), pending: null }
  expect(() => updateStudio(active, { action: 'status', after_role: 'field' }, active)).toThrow()
  expect(() => updateStudio(active, { action: 'status', before: 2 }, another)).toThrow()
  expect(updateStudio(poll, { action: 'status' }, another)).toEqual(another)
  expect(() => parseStudio({ ...active, turns: [second, first] })).toThrow()
  expect(() => parseStudio({ ...active, turns: [{ ...second, decision: 'pass' }] })).toThrow()
})

const model = { available: true, voice_required: false, may_charge: false, speaker_mapping: false, voices: [] }
const noSettings: StationSettings = { revision: 'c'.repeat(64), settings: [] }
const catalog: RadioVoices = {
  revision: 'b'.repeat(64), language: 'ko', default_model: 'studio-mic',
  speakers: [
    { speaker: 'producer', roles: ['host'], label: '진행', profile: {} },
    { speaker: 'guest', roles: ['panel'], label: '손님', profile: {
      models: [{ model: 'offline' }, { model: 'studio-mic' }],
      backchannel_models: [{ model: 'quick' }],
    } },
  ],
  models: [
    { ...model, model: 'offline', label: '오프라인', available: false },
    { ...model, model: 'quick', label: '빠른 음성', may_charge: true },
    { ...model, model: 'studio-mic', label: '목소리' },
  ],
}
it('leaves private notes, passes and missing actors silent and follows the stored choices', () => {
  const turns: StudioTurn[] = [{ ...first, decision: 'note' }, { ...first, decision: 'pass', text: null },
    first, second, { ...first, actor: 'unknown' }]
  const plan = planMix(turns, catalog, new Map())
  expect(plan.missing).toEqual(['unknown'])
  expect(plan.stems.map(s => [s.route.model, s.at, s.paid])).toEqual([
    ['studio-mic', null, false], ['quick', 1, true], ['studio-mic', null, false],
  ])
  const manual = planMix(turns, catalog, new Map([['unknown', 'guest']]), false)
  expect(manual.missing).toEqual([])
  expect(manual.stems.map(s => s.speaker)).toEqual(['producer', 'guest', 'guest'])
  expect(manual.stems.some(s => s.paid)).toBe(false)
})

it('uses explicit recording choices and never moves an overlap onto another speaker', () => {
  const last = { ...first, id: 3, backchannel: { text: '아하', at_ms: 3 } }
  const group = [first, second, last]
  const stems = (...omit: number[]) =>
    planMix(selectedSpeech(group, new Set(omit)), catalog, new Map()).stems.map(s => [s.turn, s.at])
  expect(stems(2)).toEqual([[1, null], [3, null]])
  expect(stems(1)).toEqual([[2, null], [3, 3], [3, null]])
  expect(stems(3)).toEqual([[1, null], [2, 1], [2, null]])
  expect(stems(1, 2, 3)).toEqual([])
  expect(stems()).toEqual([[1, null], [2, 1], [2, null], [3, 3], [3, null]])
})

it('shortens only zero padding between lines, preserving cues, quiet samples and the original take', async () => {
  const { stems } = planMix([first, second, { ...first, id: 3 }], catalog, new Map())
  const host = new Float32Array(240)
  host[2] = 0.2
  host[32] = 0.1
  const cue = new Float32Array(10)
  cue[5] = 0.25 // starts at frame 44 and is heard after the host finishes
  const guest = new Float32Array(240)
  guest[60] = 1 / 32768
  guest[120] = 0.3
  const last = new Float32Array(80)
  last[0] = 0.4
  const clips = [host, cue, guest, last]
  const start = vi.fn(async () => 'approved')
  const session: RadioVoiceSession = {
    current: () => true, ready: async () => true, read: async () => catalog, save: async () => catalog,
    start, listen: async () => new Blob(['test']), studio: async () => ({}),
    settings: async () => noSettings, saveSettings: async () => noSettings,
  }
  vi.stubGlobal('OfflineAudioContext', class {
    async decodeAudioData() {
      const samples = clips.shift()!
      return { length: samples.length, numberOfChannels: 1, getChannelData: () => samples }
    }
  })
  try {
    const tape = (await renderMix({ session, stems, revision: active.revision, voiceRevision: catalog.revision,
      update: vi.fn(), allowPaid: true, current: () => true, retry: async () => false }))!
    const pcm = async (ms?: number, muted = new Set<number>()) =>
      new Int16Array(await mixdown(tape, new Map(), muted, ms).arrayBuffer(), 44)
    const original = await pcm()
    expect(original.length).toBe(560)
    expect(tape.longestPauseMs).toBe(6)
    // Joins occupy [50,300) and [361,480). Keep 44 frames (1 ms) at each.
    const quick = await pcm(1)
    expect([...quick]).toEqual([...original.slice(0, 94), ...original.slice(300, 405), ...original.slice(480)])
    expect(quick[49]).toBeGreaterThan(0)
    expect(quick[94]).toBe(1)
    expect((await pcm(1, new Set([second.id])))[49]).toBe(0)
    expect((await pcm(0)).length).toBe(191)
    expect((await pcm(3)).length).toBe(442)
    expect(await pcm(tape.longestPauseMs)).toEqual(original)
    const trimmed = selectRecording(tape, new Set([second.id]))
    expect(trimmed.tracks.map(t => [t.stem.turn, t.offset])).toEqual([[1, 0], [3, 240]])
    const cut = new Int16Array(await mixdown(trimmed, new Map(), new Set()).arrayBuffer(), 44)
    expect(cut.length).toBe(320)
    expect(cut[49]).toBe(0)
    expect(cut[240]).toBe(original[480])
    const firstCut = selectRecording(tape, new Set([first.id]))
    expect(firstCut.tracks.map(t => [t.stem.turn, t.offset])).toEqual([[2, 0], [3, 240]])
    expect(selectRecording(tape, new Set([1, 2, 3])).length).toBe(0)
    expect(selectRecording(tape, new Set())).toBe(tape)
    expect(await pcm()).toEqual(original)
    expect(start).toHaveBeenCalledTimes(4)
  } finally {
    vi.unstubAllGlobals()
  }
})

it('mixes at the requested offset, supports local cue removal and never sends an out-of-range cue', async () => {
  const { stems } = planMix([first, second], catalog, new Map())
  const start = vi.fn(async () => 'approved')
  const session: RadioVoiceSession = {
    current: () => true, ready: async () => true, read: async () => catalog, save: async () => catalog,
    start, listen: async () => new Blob(['test']), studio: async () => ({}),
    settings: async () => noSettings, saveSettings: async () => noSettings,
  }
  const job = { session, stems, revision: active.revision, voiceRevision: catalog.revision,
    update: vi.fn(), allowPaid: false, current: () => true, retry: async () => false }
  await expect(renderMix(job)).rejects.toThrow()
  expect(start).not.toHaveBeenCalled()
  const lengths = [100, 10, 100, 100, 100]
  vi.stubGlobal('OfflineAudioContext', class {
    async decodeAudioData() {
      const length = lengths.shift()!
      return { length, numberOfChannels: 1, getChannelData: () => new Float32Array(length).fill(0.25) }
    }
  })
  try {
    const tape = await renderMix({ ...job, allowPaid: true })
    expect(tape!.tracks.map(t => t.offset)).toEqual([0, 44, 100])
    const before = await mixdown(tape!, new Map(), new Set()).arrayBuffer()
    const after = await mixdown(tape!, new Map([['guest', 0]]), new Set([second.id])).arrayBuffer()
    const muted = await mixdown(tape!, new Map(), new Set([second.id])).arrayBuffer()
    const level = (wav: ArrayBuffer, i: number) => new DataView(wav).getInt16(44 + 2 * i, true)
    expect(before.byteLength).toBe(44 + 2 * 200)
    expect(level(before, 43)).toEqual(level(muted, 43))
    expect(level(before, 44)).toBeGreaterThan(level(muted, 44))
    expect(level(muted, 100)).toBeGreaterThan(0)
    expect(level(after, 100)).toBe(0)
    expect(start).toHaveBeenCalledTimes(3)
    const late = await renderMix({ ...job, allowPaid: true, stems: stems.map(s => s.at === null ? s : { ...s, at: 3 }) })
    expect(late!.omitted).toEqual(['guest'])
    expect(start).toHaveBeenCalledTimes(5)
  } finally {
    vi.unstubAllGlobals()
  }
})

it('loads earlier editorial decisions separately from approved audio and rejects stale pages', () => {
  const feedback = { ...first, previous_id: null, redirect_role: null, redirect_turn_id: null, reviewer: 'copy', verdict: 'revise', feedback: '다시', turn_id: null } as const
  const accepted = { ...feedback, id: 2, previous_id: 1, verdict: 'approve', feedback: '답이 나왔어요.', turn_id: 1 } as const
  const current: StudioState = { ...active, review: { mode: 'independent', role: 'editor', auto_followup: false },
    reviews: [accepted], before_review: 2 }
  const page = { ...current, reviews: [feedback], before_review: null }
  const query = { action: 'status', before_review: 2 } as const
  const appended = updateStudio(current, query, page)
  expect(appended.reviews).toEqual([accepted, feedback])
  expect(appended.turns).toEqual(current.turns)
  expect(() => updateStudio(current, query, { ...page, revision: '6'.repeat(64) })).toThrow()
  expect(() => updateStudio(appended, query, page)).toThrow()
  expect(() => parseStudio({ ...current, reviews: [{ ...accepted, reviewer: first.actor }] })).toThrow()
  expect(() => parseStudio({ ...current, reviews: [{ ...accepted, redirect_turn_id: 1 }] })).toThrow()
  const redirect = { ...feedback, verdict: 'redirect', redirect_role: 'host', redirect_turn_id: 1 }
  expect(parseStudio({ ...page, reviews: [redirect] }).reviews[0]).toEqual(redirect)
})
