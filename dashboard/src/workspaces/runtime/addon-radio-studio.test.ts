import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, currentSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { html } from '../../lib/html'
import { AddonRadioVoices } from './addon-radio-voices'
import type { RadioVoices } from './radio-voices'
import type { StudioState, StudioTurn } from './radio-studio'
import type { LaneAddonInstanceRow } from './types'

const row: LaneAddonInstanceRow = {
  instance_id: 'installation', incarnation: 'live-instance', addon_id: 'odd-fm', title: 'Radio',
  revision: 'installed', run_id: 'broadcast', phase: { kind: 'attached' }, runtime_presence: 'live', stopping: false,
  action_schema: null, observation_seq: 1, rows_count: 0,
  package: { id: 'odd-fm', ui_category: 'voice_media',
    exported_tools: ['radio_speak', 'radio_status', 'radio_studio_cue', 'radio_studio_turn', 'radio_studio_review'] },
}
const voices: RadioVoices = {
  revision: 'a'.repeat(64), language: 'ko', default_model: null,
  speakers: [{ speaker: 'resident', label: '화자', roles: ['host'], profile: { models: [{ model: 'custom' }] } }],
  models: [{ model: 'custom', label: '음성', available: true, voice_required: false, speaker_mapping: false,
    may_charge: true, voices: [] }],
}
const empty: StudioState = {
  review: null, reviews: [], before_review: null,
  revision: 'c'.repeat(64), topic: null, studio_id: null, handoff: false, pending: null, before: null,
  ports: [{ role: 'field', label: '현장 청취', installed: true, output: 'addon:odd-fm/odd-fm.out.studio-field' }],
  next_after_role: null, turns: [],
}
const active: StudioState = {
  ...empty, review: { mode: 'direct' }, revision: 'd'.repeat(64), studio_id: 'e'.repeat(64), topic: '공연장', handoff: true,
  pending: { role: 'field', task: 'contribute', delivery_id: 'f'.repeat(64), state: 'retained' },
}
const turn: StudioTurn = {
  role: 'field', id: 2, actor: 'resident', decision: 'speak', text: '창가요.', next_role: null, backchannel: null,
}
type Request = { action: string; [key: string]: unknown }
function stub(getState: (args: Request) => unknown, voice: (args: Request) => unknown = () => voices) {
  const desk: Request[] = []
  const audio: Request[] = []
  vi.stubGlobal('fetch', vi.fn(async (url: string, init: RequestInit) => {
    expect(url).toBe('/api/v1/lane-addons/operator')
    const request = JSON.parse(String(init.body))
    expect(request).toMatchObject({ instance_id: 'installation', expected_incarnation: 'live-instance', mode: 'invoke' })
    const { tool, arguments: args } = request.arguments
    expect(['radio_studio', 'radio_voices']).toContain(tool)
    const studio = tool === 'radio_studio'
    const calls = studio ? desk : audio
    calls.push(args)
    const response = await (studio ? getState(args) : voice(args))
    return response instanceof Response ? response : Response.json({ status: 'confirmed', result: response })
  }))
  return { desk, audio }
}
function element(unavailable = false, instance = row) {
  return html`<${AddonRadioVoices} instance=${instance} epoch=${currentSessionEpoch()} unavailable=${unavailable} />`
}
async function mount() {
  const view = render(element())
  fireEvent.click(view.getByRole('button', { name: /비공개 청음실/ }))
  await view.findByText(/역할별 출력/)
  return view
}
beforeEach(() => { authSession.value = makeSignedInSession() })
afterEach(() => {
  cleanup()
  resetAuthStateForTests()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

it('only offers the studio for a live operator with all the recipient tools', () => {
  const { desk, audio } = stub(() => empty)
  const view = render(element(false, { ...row, package: { ...row.package,
    exported_tools: ['radio_status', 'radio_speak', 'radio_studio_cue', 'radio_studio_turn'] } }))
  expect(view.queryByRole('button', { name: /비공개 청음실/ })).toBeNull()
  authSession.value = makeSignedInSession({ contentAccess: 'shared_read_only' })
  view.rerender(element())
  expect(view.container.childElementCount).toBe(0)
  expect([...desk, ...audio]).toEqual([])
})

it('keeps a take without a review choice readable and clearable without offering playback', async () => {
  const decision = { ...turn, previous_id: null, redirect_role: null, redirect_turn_id: null,
    reviewer: 'editor', verdict: 'approve', feedback: null, turn_id: turn.id }
  const { audio } = stub(() => ({ ...active, review: null, pending: null, turns: [turn], reviews: [decision] }))
  const view = await mount()
  expect(view.getByLabelText('참여 기록').textContent).toContain(turn.text)
  expect(view.queryByRole('button', { name: '대화 합성' })).toBeNull()
  expect(view.queryByRole('button', { name: '다음 역할 초대' })).toBeNull()
  expect(view.getByRole('button', { name: '이번 기획 지우기' })).toBeTruthy()
  expect(audio).toEqual([{ action: 'status' }])
})

it('reserves the selected review role and leaves rejected proposals out of the player', async () => {
  const ports = [{ role: 'copy-desk', label: '제작', installed: true, output: 'addon:odd-fm/odd-fm.out.studio-copy-desk' },
    ...empty.ports]
  const review = { mode: 'independent', role: 'copy-desk', auto_followup: false } as const
  const prior = { ...turn, reviewer: 'editor', verdict: 'revise', feedback: '소장할 이유를 듣고 싶어요.',
    previous_id: null, redirect_role: null, redirect_turn_id: null, turn_id: null } as const
  const { desk, audio } = stub(req => req.action === 'start'
    ? { ...active, review, ports, handoff: false, pending: { role: 'field', task: 'revise', delivery_id: null, state: 'operator' }, reviews: [prior] }
    : req.action === 'follow_up'
      ? { ...active, review, ports, handoff: false, pending: { ...active.pending, task: 'revise' }, reviews: [prior] }
      : { ...empty, ports })
  const view = await mount()
  fireEvent.change(view.getByLabelText('기획과 주제'), { target: { value: active.topic } })
  const role = view.getByLabelText('초대할 역할') as HTMLSelectElement
  fireEvent.change(role, { target: { value: 'copy-desk' } })
  fireEvent.change(view.getByLabelText('검수 방식'), { target: { value: 'copy-desk' } })
  expect(role.value).toBe('')
  expect([...role.options].map(o => o.value)).not.toContain('copy-desk')
  fireEvent.change(role, { target: { value: 'field' } })
  fireEvent.click(view.getByRole('button', { name: '기획 시작' }))
  await view.findByRole('button', { name: '초대 중단' })
  expect(desk.at(-1)).toEqual({ action: 'start', role: 'field', review,
    topic: active.topic, revision: empty.revision, handoff: false })
  expect(view.getByLabelText('검수 기록').textContent).toContain(prior.feedback)
  fireEvent.click(view.getByRole('button', { name: '수정 요청 보내기' }))
  await waitFor(() => expect(desk.at(-1)).toEqual({ action: 'follow_up', revision: active.revision }))
  await waitFor(() => expect(view.queryByRole('button', { name: '수정 요청 보내기' })).toBeNull())
  expect(view.queryByLabelText('참여 기록')).toBeNull()
  expect(view.queryByRole('button', { name: '대화 합성' })).toBeNull()
  expect(audio).toEqual([{ action: 'status' }])
})

it('requires a separate choice to automatically send editorial requests', async () => {
  const ports = [{ role: 'copy', label: '편집', installed: true, output: 'addon:odd-fm/odd-fm.out.studio-copy' },
    ...empty.ports]
  const { desk } = stub(req => req.action === 'start' ? { ...active, ports, review: req.review } : { ...empty, ports })
  const view = await mount()
  fireEvent.change(view.getByLabelText('기획과 주제'), { target: { value: active.topic } })
  fireEvent.change(view.getByLabelText('검수 방식'), { target: { value: 'copy' } })
  fireEvent.change(view.getByLabelText('초대할 역할'), { target: { value: 'field' } })
  const automatic = view.getByRole('checkbox', { name: /수정과 재질문 자동 전송/ }) as HTMLInputElement
  expect(automatic.checked).toBe(false)
  fireEvent.click(automatic)
  fireEvent.click(view.getByRole('button', { name: '기획 시작' }))
  await view.findByRole('button', { name: '초대 중단' })
  expect(desk.at(-1)).toMatchObject({ action: 'start', handoff: false,
    review: { mode: 'independent', role: 'copy', auto_followup: true } })
})

it('stops an unsent editor redirect without authorizing the next Keeper', async () => {
  const waiting: StudioState = { ...active, review: { mode: 'independent', role: 'editor', auto_followup: false },
    pending: { task: 'redirect', role: 'field', state: 'operator', delivery_id: null } }
  const { desk } = stub(req => req.action === 'status' ? waiting : { ...waiting, pending: null, handoff: false })
  const view = await mount()
  await view.findByRole('button', { name: '다른 역할에 질문 보내기' })
  fireEvent.click(view.getByRole('button', { name: '초대 중단' }))
  await waitFor(() => expect(view.queryByRole('button', { name: '다른 역할에 질문 보내기' })).toBeNull())
  expect(desk).toEqual([{ action: 'status' }, { action: 'stop', studio_id: active.studio_id }])
})

it('recovers the current stop handle after a lost release reply without retrying the write', async () => {
  const waiting: StudioState = { ...active, review: { mode: 'independent', role: 'copy', auto_followup: false },
    pending: { task: 'revise', role: 'field', state: 'operator', delivery_id: null } }
  const sent = { ...waiting, revision: '1'.repeat(64), studio_id: '2'.repeat(64),
    pending: { ...active.pending, task: 'revise' } }
  let delivered = false
  const { desk } = stub(req => {
    if (req.action === 'follow_up') {
      delivered = true
      throw new Error('lost response')
    }
    if (req.action === 'stop') return { ...sent, pending: null }
    return delivered ? sent : waiting
  })
  const view = await mount()
  fireEvent.click(await view.findByRole('button', { name: '수정 요청 보내기' }))
  await waitFor(() => expect(view.queryByRole('button', { name: '수정 요청 보내기' })).toBeNull())
  fireEvent.click(view.getByRole('button', { name: '초대 중단' }))
  await waitFor(() => expect(desk.at(-1)).toEqual({ action: 'stop', studio_id: sent.studio_id }))
  expect(desk.map(req => req.action)).toEqual(['status', 'follow_up', 'status', 'stop'])
})

it('reads the replacement invitation after a stale stop and never cancels it without a new click', async () => {
  const reviewing: StudioState = { ...active, review: { mode: 'independent', role: 'editor', auto_followup: false },
    pending: { task: 'review', role: 'editor', state: 'retained', delivery_id: '1'.repeat(64) } }
  const released: StudioState = { ...reviewing, studio_id: '2'.repeat(64), revision: '3'.repeat(64),
    pending: { task: 'revise', role: 'field', state: 'pending', delivery_id: '4'.repeat(64) } }
  let otherTab = false
  const { desk } = stub(req => {
    if (req.action === 'status') return otherTab ? released : reviewing
    if (req.studio_id === reviewing.studio_id) {
      otherTab = true
      return Response.json({ status: 'failed_before_effect', result: { message: 'replaced' } })
    }
    return { ...released, pending: null, handoff: false }
  })
  const view = await mount()
  const stop = await view.findByRole('button', { name: '초대 중단' })
  fireEvent.click(stop)
  await view.findByRole('alert')
  expect(desk).toEqual([{ action: 'status' }, { action: 'stop', studio_id: reviewing.studio_id }, { action: 'status' }])
  fireEvent.click(stop)
  await waitFor(() => expect(view.queryByRole('button', { name: '초대 중단' })).toBeNull())
  expect(desk.at(-1)).toEqual({ action: 'stop', studio_id: released.studio_id })
})

it('commits a single start on the chosen role, stays stoppable during a slow read and rejects its late result', async () => {
  let release!: (reply: StudioState) => void
  const late = new Promise<StudioState>(resolve => { release = resolve })
  let started = false
  const { desk, audio } = stub(args => {
    if (args.action === 'start') {
      started = true
      return { ...active, next_after_role: 'field' }
    }
    if (args.action === 'stop') return { ...active, pending: null, handoff: false, revision: 'b'.repeat(64) }
    return started ? late : empty
  })
  const view = await mount()
  expect((view.getByLabelText('기획과 주제') as HTMLTextAreaElement).value).toBe('')
  fireEvent.change(view.getByLabelText('기획과 주제'), { target: { value: active.topic } })
  fireEvent.change(view.getByLabelText('초대할 역할'), { target: { value: 'field' } })
  expect((view.getByRole('button', { name: '기획 시작' }) as HTMLButtonElement).disabled).toBe(true)
  fireEvent.change(view.getByLabelText('검수 방식'), { target: { value: ':direct' } })
  const allow = view.getByRole('checkbox') as HTMLInputElement
  expect(allow.checked).toBe(false)
  fireEvent.click(allow)
  fireEvent.click(view.getByRole('button', { name: '기획 시작' }))
  const stop = await view.findByRole('button', { name: '초대 중단' })
  expect(desk).toEqual([{ action: 'status' }, { action: 'start', role: 'field', topic: active.topic,
    revision: empty.revision, handoff: true, review: { mode: 'direct' } }])
  fireEvent.click(view.getByRole('button', { name: '새로고침' }))
  await waitFor(() => expect(desk).toHaveLength(3))
  fireEvent.click(stop)
  await view.findByRole('button', { name: '다음 역할 초대' })
  expect(desk.at(-1)).toEqual({ action: 'stop', studio_id: active.studio_id })
  await act(async () => release(active))
  expect(view.queryByRole('button', { name: '초대 중단' })).toBeNull()
  expect(audio).toEqual([{ action: 'status' }])
})

it('keeps the take and selection across a status refresh, includes only speech and clears with explicit confirmation', async () => {
  const source: StudioState = { ...active, pending: null, turns: [turn], before: 2 }
  const { desk, audio } = stub(req => req.action === 'clear' ? empty : req.before
    ? { ...source, before: null, turns: [{ ...turn, id: 1, decision: 'note', text: '조용한 메모' }] } : source)
  const view = await mount()
  fireEvent.click(view.getByRole('button', { name: '이전 기록 불러오기' }))
  await view.findByLabelText('resident 청음 화자')
  const reload = view.getByRole('button', { name: '새로고침' }) as HTMLButtonElement
  fireEvent.click(reload)
  await waitFor(() => expect(reload.disabled).toBe(false))
  expect(view.getByText('조용한 메모')).toBeTruthy()
  expect(view.getByLabelText('resident 청음 화자')).toBeTruthy()
  fireEvent.click(view.getByRole('button', { name: '이번 기획 지우기' }))
  expect(desk.map(c => c.action)).toEqual(['status', 'status', 'status'])
  fireEvent.click(view.getByRole('button', { name: '지우기 확인' }))
  await view.findByLabelText('기획과 주제')
  expect(desk.at(-1)).toEqual({ action: 'clear', revision: source.revision })
  expect(audio).toHaveLength(1)
})

it('keeps a draft on the same take but never carries a handoff choice to a replacement take', async () => {
  const first = { ...active, pending: null, handoff: false }
  let take = first
  const { desk } = stub(() => take)
  const view = await mount()
  const role = () => view.getByLabelText('초대할 역할') as HTMLSelectElement
  const handoff = () => view.getByRole('checkbox', { name: /Keeper가 다음 역할/ }) as HTMLInputElement
  const invite = () => view.getByRole('button', { name: '다음 역할 초대' }) as HTMLButtonElement
  fireEvent.change(role(), { target: { value: 'field' } })
  fireEvent.click(handoff())
  async function refresh() {
    const reload = view.getByRole('button', { name: '새로고침' }) as HTMLButtonElement
    fireEvent.click(reload)
    await waitFor(() => expect(reload.disabled).toBe(false))
  }
  await refresh()
  expect([role().value, handoff().checked, invite().disabled]).toEqual(['field', true, false])
  take = { ...first, studio_id: 'a'.repeat(64), revision: 'b'.repeat(64), topic: '새 기획' }
  await refresh()
  await view.findByText('새 기획')
  fireEvent.click(invite())
  expect(desk.filter(c => c.action !== 'status')).toEqual([])
  expect([role().value, handoff().checked, invite().disabled]).toEqual(['', false, true])
})

it('excludes the chosen speech and dependent cues before authorizing a paid preview', async () => {
  vi.stubGlobal('OfflineAudioContext', class {})
  const source = { ...active, pending: null, turns: [
    { ...turn, id: 1, actor: 'unassigned' }, { ...turn, backchannel: { text: '앗', at_ms: 0 } },
  ] }
  const { audio } = stub(() => source, req => {
    if (req.action === 'status') return voices
    return Response.json({}, { status: 503 })
  })
  const view = await mount()
  const play = view.getByRole('button', { name: '대화 합성' }) as HTMLButtonElement
  fireEvent.click(view.getByText(/합성할 발언/))
  const first = view.getByLabelText(/#1 unassigned/)
  const last = view.getByLabelText(/#2 resident/)
  fireEvent.click(first)
  expect(view.queryByLabelText('unassigned 청음 화자')).toBeNull()
  expect(view.queryByLabelText(/맞장구도 합성/)).toBeNull()
  fireEvent.click(view.getByLabelText(/유료 음성/))
  expect(play.disabled).toBe(false)
  fireEvent.click(last)
  expect(play.disabled).toBe(true)
  expect(view.queryByLabelText(/유료 음성/)).toBeNull()
  fireEvent.click(last)
  expect(play.disabled).toBe(true)
  fireEvent.click(view.getByLabelText(/유료 음성/))
  fireEvent.click(play)
  await view.findByRole('alert')
  expect(audio.filter(r => r.action === 'preview')).toEqual([
    expect.objectContaining({ backchannel: false, allow_paid: true,
      studio_line: { revision: source.revision, turn_id: turn.id } }),
  ])
})

it('keeps approved audio through a transient rack failure and retries only the missing result by ID', async () => {
  const create = vi.spyOn(URL, 'createObjectURL').mockReturnValue('blob:recording')
  const revoke = vi.spyOn(URL, 'revokeObjectURL').mockImplementation(() => undefined)
  vi.spyOn(HTMLMediaElement.prototype, 'pause').mockImplementation(() => undefined)
  vi.stubGlobal('OfflineAudioContext', class {
    async decodeAudioData() {
      return { length: 8000, numberOfChannels: 1, getChannelData: () => new Float32Array(8000) }
    }
  })
  const source = { ...active, pending: null, turns: [{ ...turn, actor: 'freelance', id: 1 },
    { ...turn, backchannel: { text: '그래요?', at_ms: 7 } }] }
  let count = 0
  let interrupted = false
  const { audio } = stub(() => source, req => {
    if (req.action === 'status') return voices
    if (req.action === 'preview') return { state: 'pending', preview_id: String(++count).repeat(64) }
    if (count === 2 && !interrupted) {
      interrupted = true
      return Response.json({}, { status: 503 })
    }
    return { state: 'ready', audio_base64: btoa('voice') }
  })
  const view = await mount()
  const play = view.getByRole('button', { name: '대화 합성' }) as HTMLButtonElement
  const cast = view.getByLabelText('freelance 청음 화자')
  expect(play.disabled).toBe(true)
  fireEvent.change(cast, { target: { value: 'resident' } })
  fireEvent.click(view.getByLabelText(/유료 음성/))
  expect(play.disabled).toBe(false)
  fireEvent.click(play)
  await view.findByRole('button', { name: '결과만 다시 받기' })
  view.rerender(element(true))
  view.rerender(element())
  fireEvent.click(await view.findByRole('button', { name: '결과만 다시 받기' }))
  await view.findByLabelText('청음실 녹음 재생')
  expect(count).toBe(3)
  expect(create).toHaveBeenCalledOnce()
  const requests = audio.filter(r => r.action === 'preview')
  expect(requests.map(r => r.studio_line)).toEqual([1, 2, 2].map(turn_id => ({ revision: source.revision, turn_id })))
  expect(requests.every(r => r.allow_paid === true && !('text' in r))).toBe(true)
  expect(requests.map(r => r.backchannel)).toEqual([false, true, false])
  expect(audio.filter(r => r.action === 'preview_result').map(r => r.preview_id))
    .toEqual(['1', '2', '2', '3'].map(i => i.repeat(64)))
  view.rerender(element(true))
  expect(view.queryByLabelText('청음실 녹음 재생')).toBeNull()
  view.rerender(element())
  await view.findByLabelText('청음실 녹음 재생')
  fireEvent.click(view.getByRole('button', { name: /비공개 청음실/ }))
  expect(revoke).toHaveBeenCalledWith('blob:recording')
  expect(count).toBe(3)
})

it('keeps the last edited WAV until a replacement succeeds, even on cancellation or a refused preview', async () => {
  let sequence = 0
  vi.spyOn(URL, 'createObjectURL').mockImplementation(() => 'blob:recording-' + ++sequence)
  const revoked = vi.spyOn(URL, 'revokeObjectURL').mockImplementation(() => undefined)
  vi.spyOn(HTMLMediaElement.prototype, 'pause').mockImplementation(() => undefined)
  vi.stubGlobal('OfflineAudioContext', class {
    async decodeAudioData() {
      return { length: 256, numberOfChannels: 1, getChannelData: () => new Float32Array(256) }
    }
  })
  const source = { ...active, pending: null, turns: [turn] }
  const response = { state: 'pending', preview_id: '1'.repeat(64) }
  let answer!: (value: typeof response) => void
  let jobs = 0
  stub(() => source, req => {
    if (req.action === 'status') return { ...voices,
      speakers: [...voices.speakers, { ...voices.speakers[0], speaker: 'other' }] }
    if (req.action === 'preview_result') return { state: 'ready', audio_base64: btoa('voice') }
    jobs++
    if (jobs === 2) return new Promise(resolve => { answer = resolve })
    if (jobs === 3) return Response.json({ status: 'failed_before_effect', result: { message: '이미 처리 중' } })
    return response
  })
  const view = await mount()
  function renderAgain(first = false) {
    fireEvent.click(view.getByLabelText(/유료 음성/))
    fireEvent.click(view.getByRole('button', { name: first ? '대화 합성' : '다시 합성' }))
  }
  const download = () => view.getByText('WAV 저장').getAttribute('href')
  renderAgain(true)
  await view.findByLabelText('청음실 녹음 재생')
  fireEvent.click(view.getByText(/청음 믹서/, { selector: 'summary' }))
  fireEvent.change(view.getByLabelText('resident 음량'), { target: { value: '42' } })
  fireEvent.click(view.getByRole('button', { name: '녹음에 적용' }))
  const edited = download()
  expect(edited).toBe('blob:recording-2')
  fireEvent.change(view.getByLabelText('resident 청음 화자'), { target: { value: 'other' } })
  expect(download()).toBe(edited)
  renderAgain()
  await waitFor(() => expect(jobs).toBe(2))
  fireEvent.click(view.getByRole('button', { name: '남은 합성 취소' }))
  await act(async () => answer(response))
  expect(download()).toBe(edited)
  renderAgain()
  await view.findByRole('alert')
  expect(download()).toBe(edited)
  expect((view.getByLabelText('resident 음량') as HTMLInputElement).value).toBe('42')
  expect(revoked).not.toHaveBeenCalledWith(edited)
  renderAgain()
  await waitFor(() => expect(download()).toBe('blob:recording-3'))
  expect(revoked).toHaveBeenCalledWith(edited)
  renderAgain()
  await waitFor(() => expect(download()).toBe('blob:recording-4'))
  expect(jobs).toBe(5)
})
