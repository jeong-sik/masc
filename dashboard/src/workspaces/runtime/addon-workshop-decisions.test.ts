// @vitest-environment jsdom

import { act, fireEvent, render, waitFor, within } from '@testing-library/react'
import { expect, it, vi } from 'vitest'
import { authSession, sessionEpoch } from '../../core'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { StudyHost } from '../../shell/study-host'
import { sendRound, studyWindow } from './study-session'
import { addonAsks, readLaneAddonAsks } from './addon-asks-read'
import { ask, json, openTab, question, setupAskServer } from './addon-asks.test-fixture'
import { AddonAskCard } from './addon-asks'
import { DecisionPreview } from './addon-workshop'
import { workshopOffer, workshopRuns } from './addon-workshop-model'
import { workshopActions, type FollowUpRequest } from './addon-workshop-receipts'
import { controls, instance, progress, run, schema } from './addon-workshop.test-fixture'

const server = setupAskServer()
const guide = { ...ask('guide', '검토할 글', [question('act')]), addon_id: instance.addon_id }

function revisionPanel(sequence = controls.sequence, askId = guide.ask_id) {
  const waiting = { ...run, fields: { ...run.fields, publication: null, workshop: {
    ...progress, kind: 'waiting', ask_id: askId, delivery: { ...progress.delivery, upload: 'pending' },
    controls: { ...controls, sequence }, journal: { ...progress.journal, sequence },
  } } }
  const [decision] = workshopRuns(instance.instance_id, [waiting])
  if (!decision) throw new Error('Expected a workshop run')
  const target = {
    epoch: sessionEpoch.peek(), enabled: true, offer: workshopOffer(schema), refresh: vi.fn(),
    instance: { ...instance, configuration: { id: 'guide', revision: 'rev' } },
  }
  return html`<${DecisionPreview} target=${target} run=${decision} />`
}

function openRevision() {
  const panel = revisionPanel()
  const preview = render(panel)
  fireEvent.click(preview.getByRole('button', { name: '수정 요청' }))
  const revision = within(preview.getByRole('region', { name: '수정 요청' }))
  fireEvent.input(revision.getByRole('textbox'), { target: { value: '그림을 크게' } })
  const revise = revision.getByRole<HTMLButtonElement>('button', { name: /동의하고 수정 요청/ })
  return { preview, revise, panel }
}

async function prepareWorkshopDecision() {
  server.asks = [{ ...guide, answer_instance_id: instance.instance_id }, ask('other', '다른 글', [question('act')])]
  const view = openTab()
  const [first, other] = await view.findAllByTestId('lane-addon-ask')
  if (!first || !other) throw new Error('Expected both installations')
  const card = within(first)
  fireEvent.input(card.getByRole('textbox'), { target: { value: '검토한 초안' } })
  const observed = addonAsks.peek()
  if (observed.kind !== 'value') throw new Error('Expected open questions')
  const pending = observed.data.asks.find(row => row.declaration_id === 'guide' && row.ask_id === 'round-1')
  if (!pending) throw new Error('Missing the publication decision')
  return { card, other, view, ...openRevision(), pending }
}

it('does not revise a workshop while an answer for the same decision is in flight', async () => {
  const { card, revise } = await prepareWorkshopDecision()
  let refuse!: () => void
  server.record = () => new Promise(resolve => { refuse = () => resolve(json({ error: 'store busy' }, 503)) })
  const revisions = () => vi.mocked(globalThis.fetch).mock.calls.filter(([url, init]) =>
    String(url) === workshopActions && init?.method === 'POST')
  fireEvent.click(card.getByRole('button', { name: '질문 응답 제출' }))
  expect(server.answered).toHaveLength(1)
  expect(revise.disabled).toBe(true)
  fireEvent.click(revise)
  expect(revisions()).toHaveLength(0)
  await act(async () => { refuse() })
  await waitFor(() => expect(revise.disabled).toBe(false))
  await act(async () => { fireEvent.click(revise) })
  expect(revisions()).toHaveLength(1)
  expect(server.answered).toHaveLength(1)
})

function holdRevision(state: string) {
  const fetch = globalThis.fetch
  const sent: FollowUpRequest[] = []
  const lookups: string[] = []
  let finish!: () => void
  let status: string | undefined
  const response = (request: FollowUpRequest, value: string) =>
    json({ ...request, incarnation: instance.incarnation, state: value, result: { run: run.subject_id } })
  globalThis.fetch = async (input, init) => {
    const url = String(input)
    if (url.startsWith(workshopActions + '?')) {
      const query = new URLSearchParams(url.slice(workshopActions.length))
      const request = sent.find(item => item.request_id === query.get('request_id')
        && item.instance_id === query.get('instance_id') && (init?.method ?? 'GET') === 'GET')
      if (request) lookups.push(request.request_id)
      return status && request ? response(request, status) : json({ error: 'not found' }, 404)
    }
    if (url !== workshopActions || init?.method !== 'POST') return fetch(input, init)
    const request: FollowUpRequest = JSON.parse(String(init.body))
    sent.push(request)
    return new Promise<Response>(resolve => {
      finish = () => resolve(state === 'unverified' ? json({ error: 'offline' }, 503) : response(request, state))
    })
  }
  return { finish: () => finish(), sent, lookups, report: (next: string) => { status = next } }
}

it.each(['before', 'after'])('preserves both drafts when the workshop changes %s refusing a revision', async order => {
  const { card, preview, revise } = await prepareWorkshopDecision()
  const { finish: refuse } = holdRevision('failed_before_effect')
  fireEvent.click(revise)
  const advance = () => preview.rerender(revisionPanel(controls.sequence + 1))
  if (order === 'before') advance()
  const send = { name: '질문 응답 제출' }
  expect(card.queryByRole('button', send)).toBeNull()
  await act(async () => { refuse() })
  if (order === 'after') advance()
  const workshop = within(preview.container)
  fireEvent.click(await workshop.findByRole('button', { name: '작성한 요청 다시 열기' }))
  const note = workshop.getByRole<HTMLTextAreaElement>('textbox', { name: '무엇을 바꿀까요?' })
  const submit = workshop.getByRole<HTMLButtonElement>('button', { name: /동의하고 수정 요청/ })
  expect(note.value).toBe('그림을 크게')
  expect(card.getByRole<HTMLTextAreaElement>('textbox').value).toBe('검토한 초안')

  let finish!: () => void
  server.record = () => new Promise(resolve => { finish = () => resolve(json({ error: 'store busy' }, 503)) })
  fireEvent.click(card.getByRole('button', send))
  expect(submit.disabled).toBe(true)
  fireEvent.input(note, { target: { value: '화살표를 크게' } })
  await act(async () => { finish() })
  await waitFor(() => expect(submit.disabled).toBe(false))
  expect(note.value).toBe('화살표를 크게')
  expect(card.getByRole<HTMLTextAreaElement>('textbox').value).toBe('검토한 초안')
  expect(server.answered).toHaveLength(1)
})

it.each(['queued', 'running', 'outcome_unknown', 'confirmed', 'failed_before_effect'])(
  'shares a pending revision with the dialog for just that installation (%s)', async state => {
    const { card, other, preview, revise, pending } = await prepareWorkshopDecision()
    const { finish } = holdRevision(state)
    fireEvent.click(revise)
    const action = { name: '질문 응답 제출' }
    expect(card.queryByRole('button', action)).toBeNull()
    expect(within(other).getByRole('button', action)).toBeDefined()
    preview.unmount()
    const host = render(html`<${StudyHost} />`)
    fireEvent.click(await host.findByRole('button', { name: '이어 답하기' }))
    const dialog = within(await host.findByRole('dialog'))
    expect(dialog.queryByRole('button', action)).toBeNull()
    const link = { name: '작업실에서 확인' }
    expect(dialog.getByRole('link', link).getAttribute('href')).toBe('#/lanes/addons/guide')
    // A click dispatched from an older render must also stop at the submission boundary.
    await sendRound(pending)
    expect(server.answered).toEqual([])
    await act(async () => { finish() })
    expect(dialog.getByRole<HTMLTextAreaElement>('textbox').value).toBe('검토한 초안')
    if (state === 'failed_before_effect') {
      expect(dialog.queryByRole('link', link)).toBeNull()
      fireEvent.click(await dialog.findByRole('button', action))
      await waitFor(() => expect(server.answered).toMatchObject([{ declaration_id: 'guide', ask_id: 'round-1' }]))
    } else {
      expect(dialog.queryByRole('button', action)).toBeNull()
      await sendRound(pending)
      const destination = dialog.getByRole('link', link)
      destination.addEventListener('click', event => event.preventDefault(), { once: true })
      fireEvent.click(destination)
      expect(studyWindow.peek()).toBeNull()
      expect(server.answered).toEqual([])
    }
  },
)

it.each([
  ['unverified', 'before'], ['unverified', 'after'],
  ['outcome_unknown', 'before'], ['outcome_unknown', 'after'],
  ['queued', 'after'], ['running', 'after'],
])('keeps the %s receipt when the next observation arrives %s the reply', async (state, order) => {
  const { card, preview, revise, pending, view } = await prepareWorkshopDecision()
  const revision = holdRevision(state)
  fireEvent.click(revise)
  const action = { name: '질문 응답 제출' }
  const advance = () => preview.rerender(revisionPanel(controls.sequence + 1))
  if (order === 'before') advance()
  expect(card.queryByRole('button', action)).toBeNull()
  await act(async () => { revision.finish() })
  if (order === 'after') {
    expect(card.queryByRole('button', action)).toBeNull()
    advance()
  }
  const [sent] = revision.sent
  if (!sent) throw new Error('Expected one revision')
  const workshop = within(preview.container)
  fireEvent.click(workshop.getByText('요청 번호와 보낸 내용'))
  expect(workshop.getByText(sent.request_id)).toBeTruthy()
  expect(workshop.getByText('그림을 크게')).toBeTruthy()
  expect(workshop.queryByRole('button', { name: '작성한 요청 다시 열기' })).toBeNull()
  if (state === 'queued' || state === 'running') {
    expect(card.queryByRole('button', action)).toBeNull()
    await sendRound(pending)
    expect(server.answered).toEqual([])

    const next = { ...guide, ask_id: 'round-2', answer_instance_id: instance.instance_id }
    server.asks = [next]
    await act(async () => { await readLaneAddonAsks('manual') })
    preview.rerender(revisionPanel(controls.sequence + 2, next.ask_id))
    const before = revision.lookups.length
    revision.report('running')
    await act(async () => { fireEvent.click(workshop.getByRole('button', { name: '결과만 다시 조회' })) })
    expect(revision.lookups.slice(before)).toContain(sent.request_id)
    const current = within(view.getByTestId('lane-addon-ask'))
    const draft = current.getByRole<HTMLTextAreaElement>('textbox')
    expect(draft.value).toBe('')
    fireEvent.input(draft, { target: { value: '새 답안' } })
    await act(async () => { fireEvent.click(current.getByRole('button', action)) })
    expect(server.answered).toMatchObject([{ declaration_id: 'guide', ask_id: next.ask_id }])
    expect(revision.sent).toHaveLength(1)
    return
  }
  expect(card.getByRole<HTMLButtonElement>('button', action).disabled).toBe(false)
  const before = revision.lookups.length
  // A late lookup still refers to the earlier sequence. It cannot lock this answer again.
  revision.report(state === 'unverified' ? 'queued' : 'outcome_unknown')
  await act(async () => { fireEvent.click(workshop.getByRole('button', { name: '결과만 다시 조회' })) })
  expect(revision.lookups.slice(before)).toContain(sent.request_id)
  expect(card.getByRole<HTMLTextAreaElement>('textbox').value).toBe('검토한 초안')
  preview.unmount()
  const host = render(html`<${StudyHost} />`)
  fireEvent.click(await host.findByRole('button', { name: '이어 답하기' }))
  const dialog = within(await host.findByRole('dialog'))
  await act(async () => { fireEvent.click(dialog.getByRole('button', action)) })
  expect(server.answered).toMatchObject([{ declaration_id: 'guide', ask_id: 'round-1' }])
  expect(revision.sent).toHaveLength(1)
})

it.each(['queued', 'confirmed'])('waits for the replacement to publish before unlocking a %s decision', async state => {
  const { card, other, preview, revise, pending, panel, view } = await prepareWorkshopDecision()
  const { finish } = holdRevision(state)
  fireEvent.click(revise)
  await act(async () => { finish() })
  preview.unmount()
  const embedded = render(html`<${AddonAskCard} ask=${pending} canAnswer=${true} preview=${panel} />`)
  const embeddedCard = within(embedded.container)
  expect(embeddedCard.getByText(/작업실에 보낸 요청이 있어/)).toBeTruthy()
  expect(embeddedCard.queryByRole('link', { name: '작업실에서 확인' })).toBeNull()
  embedded.unmount()

  // No workshop is mounted. Keep the dialog open through a failed read and a restart.
  const host = render(html`<${StudyHost} />`)
  fireEvent.click(await host.findByRole('button', { name: '이어 답하기' }))
  const dialog = within(await host.findByRole('dialog'))
  const action = { name: '질문 응답 제출' }
  const refresh = async (answerWorker: string | undefined) => {
    server.asks = [{ ...guide, answer_instance_id: answerWorker }, server.asks[1]]
    await act(async () => { await readLaneAddonAsks('manual') })
  }
  await refresh(instance.instance_id)
  expect(within(other).getByRole('button', action)).toBeDefined()
  expect(card.queryByRole('button', action)).toBeNull()
  await act(async () => {
    await readLaneAddonAsks('manual', { fetchImpl: async () => json({ message: 'offline' }, 503) })
  })
  await refresh(undefined)
  expect(dialog.queryByRole('button', action)).toBeNull()
  await sendRound(pending)
  expect(server.answered).toEqual([])
  await refresh('replacement')
  const [restored] = within(view.container).getAllByTestId('lane-addon-ask')
  if (!restored) throw new Error('Expected the installation card after the restart')
  for (const scope of [within(restored), dialog]) {
    expect(scope.getByRole<HTMLTextAreaElement>('textbox').value).toBe('검토한 초안')
    expect(scope.getByRole<HTMLButtonElement>('button', action).disabled).toBe(false)
  }
  await act(async () => { fireEvent.click(dialog.getByRole('button', action)) })
  expect(server.answered).toMatchObject([{ declaration_id: 'guide', ask_id: 'round-1' }])
})

it('locks a revision from its run when the ask list is unavailable and ignores an older read', async () => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  const { preview, revise } = openRevision()
  let finish!: () => void
  const earlier = readLaneAddonAsks('manual', { fetchImpl: () => new Promise<Response>(resolve => {
    finish = () => resolve(json({ asks: [{ ...guide, answer_instance_id: 'earlier' }] }))
  }) })
  await waitFor(() => expect(finish).toBeDefined())
  await act(async () => { fireEvent.click(revise) })
  preview.unmount()
  finish()
  await earlier
  const host = render(html`<${StudyHost} />`)
  fireEvent.click(await host.findByRole('button', { name: '답하기' }))
  const dialog = within(await host.findByRole('dialog'))
  expect(dialog.getByRole('link', { name: '작업실에서 확인' })).toBeTruthy()
  server.asks = [{ ...guide, answer_instance_id: instance.instance_id }]
  await act(async () => { await readLaneAddonAsks('manual') })
  expect(dialog.queryByRole('button', { name: '질문 응답 제출' })).toBeNull()
  expect(dialog.getByRole<HTMLTextAreaElement>('textbox').disabled).toBe(true)
})
