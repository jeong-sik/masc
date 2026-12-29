// @vitest-environment jsdom

import { graphqlOperation, graphqlVariables } from '../../test-support/graphql-request'
import { html } from '../../lib/html'
import { act, render, within } from '@testing-library/react'
import { setUiLang } from '../../lib/copy'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests, resourceCache } from '../../core'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makePlayerSession, makeSignedInSession, makeSignedOutSession } from '../../test-support/auth-session'
import { sayYes } from '../../test-support/confirm'
import { renderInShell } from '../../test-support/relay-shell'
import { stillClock } from '../../test-support/still-clock'
import { PromptsTab, SavedPromptPreview } from './prompts-tab'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
}

async function flushUi(ms = 25): Promise<void> {
  await new Promise(resolve => setTimeout(resolve, ms))
}

const DEFAULT_TEXT = '<world>\n</world>'

/** A prompt that runs on its default. */
function prompt(key: string, fields: Record<string, unknown> = {}) {
  return {
    id: `prompt:${key}`,
    key,
    category: 'keeper',
    operatorSurface: 'PRIMARY',
    authoringIssues: [],
    description: `${key} 설명`,
    effective: DEFAULT_TEXT,
    source: 'FILE',
    fileValue: DEFAULT_TEXT,
    filePath: '/workspace/.masc/config/prompts/keeper.md',
    override: null,
    revision: 'the default',
    templateVariables: [],
    ...fields,
  }
}

/** What an operator saved for a key. */
function savedText(key: string, value: string, fields: Record<string, unknown> = {}) {
  return { id: `text:${key}`, key, value, heldBackReason: null, defaultMoved: false, revision: `over ${value}`, ...fields }
}

/** A prompt that runs on a saved text. */
function savedPrompt(key: string, value: string, fields: Record<string, unknown> = {}) {
  const override = savedText(key, value, fields)
  return prompt(key, { effective: value, source: 'OVERRIDE', override, revision: override.revision })
}

type WriteField = 'savePromptOverride' | 'deletePromptOverride'

const answerSaved = (row: unknown) => ({ savePromptOverride: { __typename: 'PromptOverrideSaved', prompt: row, curatorRefresh: null } })
const answerDeleted = (key: string, row: unknown) =>
  ({ deletePromptOverride: { __typename: 'PromptOverrideDeleted', deletedId: `text:${key}`, prompt: row, curatorRefresh: null } })
const answerMoved = (field: WriteField, row: unknown) => ({ [field]: { __typename: 'PromptOverrideMoved', prompt: row } })
const answerRefused = (field: WriteField, reason: string) => ({ [field]: { __typename: 'PromptOverrideRefused', reason } })

interface WriteInput {
  readonly expectedRevision: string
  readonly promptId?: string
  readonly overrideId?: string
  readonly value?: string
}

/** Serves the list as `rows` has it at each read, and answers each write with what `answer` gives: the data, or a whole response. */
function serve(
  rows: readonly unknown[] | (() => readonly unknown[] | Promise<readonly unknown[]>),
  answer: (input: WriteInput) => unknown,
  heldBack: readonly unknown[] = [],
) {
  const writes: WriteInput[] = []
  let listReads = 0
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    if (graphqlOperation(input, init) === 'PromptsTabCatalogQuery') {
      listReads += 1
      const prompts = typeof rows === 'function' ? await rows() : rows
      return jsonResponse({ data: { prompts: { prompts, heldBack } } })
    }
    if (init?.method !== 'POST') return jsonResponse({})
    const write = graphqlVariables(input, init)?.input as WriteInput
    writes.push(write)
    const answered = await answer(write)
    return answered instanceof Response ? answered : jsonResponse({ data: answered })
  }) as typeof fetch
  return { writes, listReads: () => listReads }
}

/** An answer that comes when the test says so. */
function held<T>() {
  let release: (value: T) => void = () => {}
  const answer = new Promise<T>(resolve => { release = resolve })
  return { answer, release }
}

/** How long something new has to stand before a press on it is taken. */
const SETTLED = 500

describe('Runtime → Prompts', () => {
  let container: HTMLDivElement
  let originalFetch: typeof globalThis.fetch

  beforeEach(() => {
    originalFetch = globalThis.fetch
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    authSession.value = makeSignedInSession({ role: 'admin' })
    resourceCache.clearAll()
    resetShellStateForTests()
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    // Drafts and requests outlast the tab within a session; a new one starts empty.
    bumpSessionEpoch()
    resetShellStateForTests()
    container.remove()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
  })

  let clock: ReturnType<typeof stillClock>
  const mount = (linkedPrompt?: string) => {
    clock = stillClock()
    renderInShell(html`<${PromptsTab} title="공유 프롬프트" linkedPrompt=${linkedPrompt} />`, { container })
  }
  const lastToast = () => shellToasts.value.at(-1)
  const listKeys = () => Array.from(container.querySelectorAll<HTMLElement>('[data-prompt-key]')).map(n => n.dataset.promptKey)
  const pick = async (key: string) => {
    const row = await vi.waitFor(() => {
      const found = container.querySelector<HTMLButtonElement>(`[data-prompt-key="${key}"]`)
      expect(found).not.toBeNull()
      return found!
    })
    row.click()
    await flushUi()
  }
  const click = (selector: string) => {
    const el = container.querySelector<HTMLButtonElement>(selector)
    expect(el).not.toBeNull()
    el!.click()
  }
  /** Presses what has stood there for a while. */
  const press = (selector: string) => {
    clock.pass(SETTLED)
    click(selector)
  }
  const editor = () => container.querySelector<HTMLTextAreaElement>('textarea')
  const type = async (text: string) => {
    const area = container.querySelector<HTMLTextAreaElement>('textarea')!
    area.value = text
    area.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi()
  }

  it('keeps the saved judge preview when its linked editor has a draft or switches to another prompt', async () => {
    const server = serve([prompt('keeper'), { ...savedPrompt('judge.effect', 'review this action'), category: 'judge' }],
      () => jsonResponse({}))
    clock = stillClock()
    await act(async () => {
      renderInShell(html`
        <${PromptsTab} title="공유 프롬프트" linkedPrompt="judge.effect" />
        <${SavedPromptPreview} promptKey="judge.effect" />
        <${SavedPromptPreview} promptKey="removed.prompt" />
      `, { container })
    })
    await vi.waitFor(() => expect(editor()?.value).toBe('review this action'))
    await act(() => type('draft for the next review'))
    expect(editor()?.value).toBe('draft for the next review')
    expect(within(container).getByTestId('saved-prompt-preview').textContent).toBe('review this action')
    await act(() => pick('keeper'))
    expect(editor()?.value).toBe(DEFAULT_TEXT)
    expect(within(container).getByTestId('saved-prompt-preview').textContent).toBe('review this action')
    expect(server.writes).toEqual([])
  })

  it('drops the saved preview and explains lost access without reading the catalog again', async () => {
    const server = serve([prompt('judge.effect', { effective: 'visible to members' })], () => jsonResponse({}))
    clock = stillClock()
    await act(async () => {
      renderInShell(html`<${SavedPromptPreview} promptKey="judge.effect" />`, { container })
    })
    const view = within(container)
    await vi.waitFor(() => expect(view.getByTestId('saved-prompt-preview').textContent).toBe('visible to members'))
    await act(async () => {
      authSession.value = makePlayerSession()
      bumpSessionEpoch()
    })
    await vi.waitFor(() => expect(view.getByRole('status').textContent).toContain('권한'))
    expect(view.queryByText('visible to members')).toBeNull()
    expect(server.listReads()).toBe(1)
  })

  it('does not open the wrong editor when a prompt link no longer resolves', async () => {
    serve([prompt('keeper')], () => jsonResponse({}))
    mount('removed.prompt')
    await vi.waitFor(() => expect(listKeys()).toContain('keeper'))
    expect(editor()).toBeNull()
    await pick('keeper')
    expect(editor()?.value).toBe(DEFAULT_TEXT)
  })

  it('lists the prompts an operator writes, and the fragments only when asked', async () => {
    serve([prompt('keeper.worldview'), prompt('keeper.world.active_goals.row', { operatorSurface: 'FRAGMENT' })], () => jsonResponse({}))
    mount()
    await vi.waitFor(() => expect(listKeys()).toEqual(['keeper.worldview']))
    container.querySelector<HTMLInputElement>('input[type="checkbox"]')!.click()
    await vi.waitFor(() => expect(listKeys()).toEqual(['keeper.worldview', 'keeper.world.active_goals.row']))
  })

  it('lists prompts by what they are for, by name, and finds one by name, group or key', async () => {
    serve([
      prompt('judge.effect', { category: 'judge' }), prompt('keeper.new_one'), prompt('keeper'), prompt('keeper.worldview'),
      prompt('keeper.world.goal_row', { operatorSurface: 'FRAGMENT' }),
    ], () => jsonResponse({}))
    const groups = () => Array.from(container.querySelectorAll('.pr-group')).map(group => [
      group.querySelector('h4')?.textContent,
      ...Array.from(group.querySelectorAll('.pr-row > span:first-child')).map(name => name.textContent),
    ])
    const search = async (text: string) => {
      const box = container.querySelector<HTMLInputElement>('[aria-label="프롬프트 찾기"]')!
      box.value = text
      box.dispatchEvent(new Event('input', { bubbles: true }))
      await flushUi()
    }
    mount()
    // The prompt a person edits most is first, and one this screen has no name for is last.
    await vi.waitFor(() => expect(listKeys()).toEqual(['keeper', 'keeper.worldview', 'judge.effect', 'keeper.new_one']))
    expect(groups().map((group) => group.length - 1)).toEqual([2, 1, 1])
    await search('판정')
    expect(listKeys()).toEqual(['judge.effect'])
    await search('worldview')
    expect(listKeys()).toEqual(['keeper.worldview'])
    await search('')
    container.querySelector<HTMLInputElement>('input[type="checkbox"]')!.click()
    await flushUi()
    expect(groups().at(-1)).toEqual(['조각 · keeper', 'keeper.world.goal_row'])

    // The English screen keeps the server's own names.
    act(() => setUiLang('en'))
    expect(groups()[0]).toEqual(['Every Keeper', 'keeper', 'keeper.worldview'])
    act(() => setUiLang(null))
  })

  it('lists a prompt whose source or kind it does not know, and says the source as it came', async () => {
    serve([prompt('keeper.worldview'), prompt('keeper.elsewhere', { operatorSurface: 'PLUGIN', source: 'REMOTE' })], () => jsonResponse({}))
    mount()
    await vi.waitFor(() => expect(listKeys()).toEqual(['keeper.worldview', 'keeper.elsewhere']))
    expect(container.querySelector('[data-prompt-key="keeper.elsewhere"]')?.textContent).toContain('REMOTE')
  })

  it('saves the edited text over the one on the screen, and shows the answer without reading the list again', async () => {
    const text = '<world>\n증거를 남긴 일을 잘한 일로 친다\n</world>'
    const server = serve([prompt('keeper.worldview')], () => answerSaved(savedPrompt('keeper.worldview', text)))
    mount()
    await pick('keeper.worldview')
    await type(text)
    press('[data-testid="prompt-save"]')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="prompt-clear"]')).not.toBeNull())
    expect(server.writes).toEqual([{ promptId: 'prompt:keeper.worldview', expectedRevision: 'the default', value: text }])
    // The editor stays, with nothing left to save in it.
    await vi.waitFor(() => expect(editor()?.readOnly).toBe(false))
    expect(editor()?.value).toBe(text)
    expect(container.querySelector<HTMLButtonElement>('[data-testid="prompt-save"]')?.disabled).toBe(true)
    expect(server.listReads()).toBe(1)
  })

  it('opens on the editor, and offers the shipped text to compare once there is an override', async () => {
    serve([prompt('keeper.worldview', { effective: 'as shipped' }), savedPrompt('keeper.identity', 'mine')], () => jsonResponse({}))
    mount()
    await pick('keeper.worldview')
    expect(editor()?.value).toBe('as shipped')
    expect(container.querySelector<HTMLButtonElement>('[data-testid="prompt-save"]')?.disabled).toBe(true)
    expect(container.querySelector('[data-view]')).toBeNull()
    await pick('keeper.identity')
    click('[data-view="compare"]')
    await flushUi()
    expect(container.querySelector('[data-testid="prompt-override-diff"]')).not.toBeNull()
    click('[data-view="text"]')
    await flushUi()
    expect(editor()?.value).toBe('mine')
  })

  it('does not save over a text somebody else saved meanwhile, shows it beside the draft, and saves over it next', async () => {
    let now = prompt('keeper.worldview')
    const server = serve(() => [now], ({ expectedRevision, value = '' }) => {
      if (expectedRevision !== now.revision) return answerMoved('savePromptOverride', now)
      now = savedPrompt('keeper.worldview', value)
      return answerSaved(now)
    })
    mount()
    await pick('keeper.worldview')
    await type('mine')
    now = savedPrompt('keeper.worldview', 'theirs')
    press('[data-testid="prompt-save"]')
    const changes = () => container.querySelector('[data-testid="prompt-changed-diff"]')
    await vi.waitFor(() => expect(changes()?.textContent).toContain('theirs'))
    await vi.waitFor(() => expect(editor()?.readOnly).toBe(false))
    expect(editor()?.value).toBe('mine')
    expect(lastToast()?.message).toContain('그사이 글이 바뀌어 저장하지 않았습니다')

    // The other text has only just come: a press now was aimed at the one before.
    click('[data-testid="prompt-save"]')
    await flushUi()
    expect(server.writes).toHaveLength(1)
    press('[data-testid="prompt-save"]')
    await vi.waitFor(() => expect(changes()).toBeNull())
    expect(server.writes.at(-1)).toEqual({ promptId: 'prompt:keeper.worldview', expectedRevision: 'over theirs', value: 'mine' })
    expect(editor()?.value).toBe('mine')
  })

  it('shows what changed when the list is read again under a draft', async () => {
    let now = prompt('keeper.worldview')
    serve(() => [now], () => jsonResponse({}))
    mount()
    await pick('keeper.worldview')
    await type('mine')
    expect(container.querySelector('[data-testid="prompt-changed"]')).toBeNull()
    now = savedPrompt('keeper.worldview', 'theirs')
    click('.refresh-btn')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="prompt-changed-diff"]')?.textContent).toContain('theirs'))
    expect(editor()?.value).toBe('mine')
  })

  it('drops the saved text it shows and keeps a draft the operator has not saved', async () => {
    const server = serve(
      [savedPrompt('judge.board', 'mine')],
      () => answerDeleted('judge.board', prompt('judge.board')),
    )
    mount()
    await pick('judge.board')
    await type('my unsaved draft')
    click('[data-testid="prompt-clear"]')
    await flushUi()
    expect(server.writes).toEqual([])
    await sayYes(container, '기본 글로 되돌리기')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="prompt-clear"]')).toBeNull())
    expect(server.writes).toEqual([{ overrideId: 'text:judge.board', expectedRevision: 'over mine' }])
    expect(editor()?.value).toBe('my unsaved draft')
  })

  it('drops no text that was saved meanwhile, and shows it', async () => {
    const theirs = savedPrompt('judge.board', 'theirs')
    let now = savedPrompt('judge.board', 'mine')
    serve(() => [now], () => {
      now = theirs
      return answerMoved('deletePromptOverride', theirs)
    })
    mount()
    await pick('judge.board')
    click('[data-testid="prompt-clear"]')
    await sayYes(container, '기본 글로 되돌리기')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="prompt-refusal"]')?.textContent).toContain('그사이 글이 바뀌었습니다'))
    expect(editor()?.value).toBe('theirs')
  })

  it('takes the question back when the saved text it asks about is another', async () => {
    let now = savedPrompt('judge.board', 'mine')
    serve(() => [now], () => jsonResponse({}))
    mount()
    await pick('judge.board')
    click('[data-testid="prompt-clear"]')
    await within(container).findByRole('dialog')
    now = savedPrompt('judge.board', 'theirs')
    click('.refresh-btn')
    await vi.waitFor(() => expect(editor()?.value).toBe('theirs'))
    expect(within(container).queryByRole('dialog')).toBeNull()
  })

  it('holds the editor read-only while a save is in flight', async () => {
    const save = held<unknown>()
    const server = serve([prompt('keeper.worldview')], () => save.answer)
    mount()
    await pick('keeper.worldview')
    await type('first')
    press('[data-testid="prompt-save"]')
    await vi.waitFor(() => expect(server.writes).toHaveLength(1))
    expect(editor()?.readOnly).toBe(true)
    save.release(answerSaved(savedPrompt('keeper.worldview', 'first')))
    await vi.waitFor(() => expect(editor()?.readOnly).toBe(false))
  })

  it('keeps a prompt read-only while its save is in flight, after another prompt is picked and back', async () => {
    const save = held<unknown>()
    const server = serve([prompt('keeper.worldview'), prompt('keeper.identity')], () => save.answer)
    mount()
    await pick('keeper.worldview')
    await type('first')
    press('[data-testid="prompt-save"]')
    await vi.waitFor(() => expect(server.writes).toHaveLength(1))
    await pick('keeper.identity')
    await pick('keeper.worldview')
    expect(editor()?.readOnly).toBe(true)
    expect(container.querySelector<HTMLButtonElement>('[data-testid="prompt-save"]')?.disabled).toBe(true)
    save.release(answerSaved(savedPrompt('keeper.worldview', 'first')))
    await vi.waitFor(() => expect(editor()?.readOnly).toBe(false))
    expect(Array.from(container.querySelectorAll('[role="listitem"]')).some(n => n.textContent?.includes('저장 안 함'))).toBe(false)
    expect(server.writes).toHaveLength(1)
  })

  it('tells a refusal that arrives while another prompt is open, and shows it again on return', async () => {
    const save = held<unknown>()
    serve([prompt('keeper.worldview'), prompt('keeper.identity')], () => save.answer)
    mount()
    await pick('keeper.worldview')
    await type('<world>{{goal}}</world>')
    press('[data-testid="prompt-save"]')
    await pick('keeper.identity')
    save.release(answerRefused('savePromptOverride', 'SERVER-REASON'))
    await vi.waitFor(() =>
      expect(shellToasts.value.some(t => t.tone === 'error' && t.message.includes('이 세계의 가치관') && t.message.includes('SERVER-REASON'))).toBe(true))
    await pick('keeper.worldview')
    expect(container.querySelector('[data-testid="prompt-refusal"]')?.textContent).toContain('SERVER-REASON')
    expect(editor()?.value).toBe('<world>{{goal}}</world>')
  })

  it('tells a refusal that arrives after leaving the screen, and shows it with the draft on return', async () => {
    const save = held<unknown>()
    serve([prompt('keeper.worldview')], () => save.answer)
    mount()
    await pick('keeper.worldview')
    await type('<world>{{goal}}</world>')
    press('[data-testid="prompt-save"]')
    await flushUi()
    render(null, { container })
    await flushUi()
    expect(container.querySelector('[data-testid="settings-prompts"]')).toBeNull()
    save.release(answerRefused('savePromptOverride', 'SERVER-REASON'))
    await vi.waitFor(() => expect(lastToast()?.message).toContain('SERVER-REASON'))
    expect(lastToast()?.tone).toBe('error')
    expect(lastToast()?.message).toContain('이 세계의 가치관')
    mount()
    await pick('keeper.worldview')
    expect(container.querySelector('[data-testid="prompt-refusal"]')?.textContent).toContain('SERVER-REASON')
    expect(editor()?.value).toBe('<world>{{goal}}</world>')
  })

  it('sends one request per prompt, from the editor or the held-back banner', async () => {
    const save = held<unknown>()
    const override = savedText('keeper.worldview', 'old', { heldBackReason: 'template variable {{post}} is no longer declared' })
    const server = serve([prompt('keeper.worldview', { override, revision: override.revision })], () => save.answer, [override])
    mount()
    await pick('keeper.worldview')
    await type('second')
    press('[data-testid="prompt-save"]')
    await vi.waitFor(() => expect(server.writes).toHaveLength(1))
    click('[data-testid="prompts-held-back-clear"]')
    await flushUi()
    expect(within(container).queryByRole('dialog')).toBeNull()
    expect(server.writes).toHaveLength(1)
    // The text that was held back is the one that was saved anew, and it is in force.
    save.release(answerSaved(savedPrompt('keeper.worldview', 'second')))
    await vi.waitFor(() => expect(container.querySelector('[data-testid="prompts-held-back"]')).toBeNull())
  })

  it.each([
    ['no answer came back', () => { throw new TypeError('Failed to fetch') }],
    ['the answer cannot be read', () => jsonResponse('saved')],
  ] as const)('says the outcome is unknown, keeps the draft and reads the list again when %s', async (_case, answer) => {
    const server = serve([prompt('keeper.worldview')], answer)
    mount()
    await pick('keeper.worldview')
    await type('<world>maybe</world>')
    press('[data-testid="prompt-save"]')
    await vi.waitFor(() => expect(container.querySelector('[data-testid="prompt-refusal"]')?.textContent).toContain('결과를 알 수 없습니다'))
    expect(server.listReads()).toBe(2)
    expect(editor()?.value).toBe('<world>maybe</world>')
    expect(container.querySelector<HTMLButtonElement>('[data-testid="prompt-save"]')?.disabled).toBe(false)
  })

  it('leaves nothing to save when the list says that a save without an answer was made', async () => {
    let now = prompt('keeper.worldview')
    const list = held<void>()
    let isWritten = false
    const server = serve(async () => {
      if (isWritten) await list.answer
      return [now]
    }, ({ value = '' }) => {
      now = savedPrompt('keeper.worldview', value)
      isWritten = true
      throw new TypeError('Failed to fetch')
    })
    mount()
    await pick('keeper.worldview')
    await type('<world>maybe</world>')
    press('[data-testid="prompt-save"]')
    await vi.waitFor(() => expect(server.listReads()).toBe(2))
    expect(editor()?.readOnly).toBe(true)
    list.release()
    await vi.waitFor(() => expect(editor()?.readOnly).toBe(false))
    expect(editor()?.value).toBe('<world>maybe</world>')
    expect(container.querySelector<HTMLButtonElement>('[data-testid="prompt-save"]')?.disabled).toBe(true)
    expect(container.querySelector('[data-testid="prompt-changed"]')).toBeNull()
  })

  it('does not put the old text back when a list read that was out at the save answers after it', async () => {
    const older = held<readonly unknown[]>()
    const save = held<unknown>()
    const lists = [[prompt('keeper.worldview')], older.answer, [savedPrompt('keeper.worldview', 'NEW TEXT')]]
    const server = serve(() => lists.shift() ?? [], () => save.answer)
    mount()
    await pick('keeper.worldview')
    await type('NEW TEXT')
    press('[data-testid="prompt-save"]')
    click('.refresh-btn')
    await vi.waitFor(() => expect(server.listReads()).toBe(2))
    save.release(answerSaved(savedPrompt('keeper.worldview', 'NEW TEXT')))
    await vi.waitFor(() => expect(server.listReads()).toBe(3))
    older.release([prompt('keeper.worldview')])
    await flushUi(50)
    expect(editor()?.value).toBe('NEW TEXT')
  })

  it('tells the operator, without naming the prompt, that a session change lost the answer of a request in flight', async () => {
    serve([prompt('keeper.worldview')], () => new Promise(() => {}))
    mount()
    await pick('keeper.worldview')
    await type('lost')
    press('[data-testid="prompt-save"]')
    await flushUi()
    act(() => bumpSessionEpoch())
    await vi.waitFor(() => expect(lastToast()?.message).toContain('세션이 바뀌어서'))
    expect(lastToast()?.tone).toBe('warning')
    expect(lastToast()?.message).not.toContain('이 세계의 가치관')
  })

  it('tells a refusal in a toast even while that prompt is open', async () => {
    const override = savedText('keeper.worldview', 'old', { heldBackReason: 'template variable {{post}} is no longer declared' })
    serve(
      [prompt('keeper.worldview', { override, revision: override.revision })],
      () => answerRefused('deletePromptOverride', 'SERVER-REASON'),
      [override],
    )
    mount()
    await pick('keeper.worldview')
    click('[data-testid="prompts-held-back-clear"]')
    await sayYes(container, '지우기')
    await vi.waitFor(() => expect(lastToast()?.message).toContain('SERVER-REASON'))
    expect(lastToast()?.tone).toBe('error')
    expect(lastToast()?.message).toContain('저장한 글을 지우지 못했습니다')
    expect(container.querySelector('[data-testid="prompt-refusal"]')?.textContent).toContain('SERVER-REASON')
  })

  it('tells an unknown outcome in a toast when the list cannot be read again either, and keeps the list it has', async () => {
    let wrote = false
    serve(() => {
      if (wrote) throw new TypeError('Failed to fetch')
      return [prompt('keeper.worldview')]
    }, () => {
      wrote = true
      throw new TypeError('Failed to fetch')
    })
    mount()
    await pick('keeper.worldview')
    await type('<world>maybe</world>')
    press('[data-testid="prompt-save"]')
    await vi.waitFor(() => expect(lastToast()?.message).toContain('결과를 알 수 없습니다'))
    expect(lastToast()?.tone).toBe('warning')
    expect(lastToast()?.message).toContain('목록도 다시 읽지 못했습니다')
    await vi.waitFor(() => expect(container.querySelector('.pr-pane--list [role="alert"]')?.textContent).toContain('다시 읽지 못했습니다'))
    expect(listKeys()).toEqual(['keeper.worldview'])
  })

  it('names no prompt of the old session when the session changes while the list is read again', async () => {
    const list = held<readonly unknown[]>()
    let wrote = false
    const server = serve(() => (wrote ? list.answer : [prompt('keeper.worldview')]), () => {
      wrote = true
      throw new TypeError('Failed to fetch')
    })
    mount()
    await pick('keeper.worldview')
    await type('x')
    press('[data-testid="prompt-save"]')
    await vi.waitFor(() => expect(server.listReads()).toBe(2))
    act(() => bumpSessionEpoch())
    list.release([prompt('keeper.worldview')])
    await flushUi(100)
    expect(shellToasts.value.some(t => t.message.includes('세션이 바뀌어서'))).toBe(true)
    expect(shellToasts.value.some(t => t.message.includes('이 세계의 가치관'))).toBe(false)
  })

  it('keeps a draft when another prompt is picked and back again, and asks before a reload loses it', async () => {
    serve([prompt('keeper.worldview'), prompt('keeper.identity')], () => jsonResponse({}))
    mount()
    await pick('keeper.worldview')
    await type('<world>draft</world>')
    await pick('keeper.identity')
    expect(container.querySelector<HTMLTextAreaElement>('textarea')?.value).not.toContain('draft')
    await pick('keeper.worldview')
    expect(container.querySelector<HTMLTextAreaElement>('textarea')?.value).toBe('<world>draft</world>')

    const asksBeforeReload = () => !window.dispatchEvent(new Event('beforeunload', { cancelable: true }))
    expect(asksBeforeReload()).toBe(true)
    click('[data-testid="prompt-discard"]')
    await vi.waitFor(() => expect(asksBeforeReload()).toBe(false))
  })

  it('deletes the selected held-back text across null entries without reading the list again', async () => {
    const heldBackReason = 'template variable {{post}} is no longer declared'
    const server = serve(
      [prompt('keeper.worldview')],
      ({ overrideId = '' }) => answerDeleted(overrideId.replace('text:', ''), null),
      [
        null,
        savedText('judge.board', 'first', { heldBackReason }),
        null,
        savedText('judge.effect', 'second', { heldBackReason }),
      ],
    )
    const rows = () => container.querySelectorAll('[data-testid="prompts-held-back-clear"]')
    mount()
    await vi.waitFor(() => expect(rows()).toHaveLength(2))
    const heldBack = container.querySelector<HTMLElement>('[data-testid="prompts-held-back"]')!
    expect(heldBack.getAttribute('role')).toBeNull()
    const heldBackAlert = heldBack.querySelector<HTMLElement>('[role="alert"]')!
    expect(heldBackAlert.textContent).toContain('저장했지만 서버가 쓰지 않는 글 2개')
    for (const btn of heldBack.querySelectorAll('button')) {
      expect(heldBackAlert.contains(btn)).toBe(false)
    }
    click('[data-testid="prompts-held-back-clear"]')
    await flushUi()
    expect(server.writes).toEqual([])
    await sayYes(container, '지우기')
    await vi.waitFor(() => expect(rows()).toHaveLength(1))
    expect(container.querySelector('[data-testid="prompts-held-back"]')?.textContent).toContain('judge.effect')
    expect(server.writes).toEqual([{ overrideId: 'text:judge.board', expectedRevision: 'over first' }])
    expect(server.listReads()).toBe(1)
  })

  it.each([
    ['the text', () => answerRefused('savePromptOverride', 'unexpected template variable {{goal}}')],
    ['the request', () => jsonResponse({ error: 'unexpected template variable {{goal}}' }, 400)],
  ] as const)('keeps the draft and says why when the server refuses %s', async (_case, answer) => {
    const server = serve([prompt('keeper.worldview')], answer)
    mount()
    await pick('keeper.worldview')
    await type('<world>{{goal}}</world>')
    press('[data-testid="prompt-save"]')
    const refusal = await vi.waitFor(() => {
      const el = container.querySelector('[data-testid="prompt-refusal"]')
      expect(el).not.toBeNull()
      return el!
    })
    expect(refusal.textContent).toContain('저장하지 못했습니다')
    expect(refusal.textContent).toContain('unexpected template variable {{goal}}')
    expect(editor()?.value).toBe('<world>{{goal}}</world>')
    expect(server.listReads()).toBe(1)
  })

  it('offers no editor to a worker session that lacks admin permission', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    serve([prompt('keeper.worldview')], () => jsonResponse({}))
    mount()
    await pick('keeper.worldview')
    expect(container.querySelector('textarea')).toBeNull()
    expect(container.querySelector('[data-testid="prompt-effective"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="prompts-admin-locked"]')).not.toBeNull()
  })

  it.each([
    ['player', () => makePlayerSession()],
    ['signed_out', () => makeSignedOutSession()],
  ] as const)(
    'reads no prompt for a %s session',
    async (_label, makeSession) => {
      authSession.value = makeSession()
      const fetchSpy = vi.fn(async () => jsonResponse({ error: 'not found' }, 404))
      globalThis.fetch = fetchSpy as typeof fetch

      mount()
      await flushUi(40)

      expect(container.querySelector('[data-testid="prompts-mode-notice"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="prompts-admin-locked"]')).toBeNull()
      expect(fetchSpy).not.toHaveBeenCalled()
    },
  )

  it('wires data-shortcut-search and IME-safe KeyJ/KeyK/Enter selection on the prompt list', async () => {
    serve([prompt('keeper.first'), prompt('keeper.second')], () => jsonResponse({}))
    mount()
    await vi.waitFor(() => {
      expect(listKeys()).toEqual(['keeper.first', 'keeper.second'])
    })
    expect(container.querySelector('input[type="search"][data-shortcut-search="true"]')).not.toBeNull()
    const promptSearch = container.querySelector<HTMLInputElement>('input[type="search"][data-shortcut-search="true"]')!
    window.dispatchEvent(new KeyboardEvent('keydown', { key: '/', bubbles: true, cancelable: true }))
    expect(document.activeElement).toBe(promptSearch)
    promptSearch.blur()

    // Composing IME keydown must be ignored.
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'j', code: 'KeyJ', isComposing: true, bubbles: true, cancelable: true }))
    expect(container.querySelector('[data-kbd-cursor="true"]')).toBeNull()

    // The first prompt is open already, so a Korean IME KeyJ moves to the second, KeyK back, and KeyJ there again.
    expect(container.querySelectorAll('[role="listitem"] button')[0]?.getAttribute('aria-current')).toBe('true')
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'ㅓ', code: 'KeyJ', bubbles: true, cancelable: true }))
    await vi.waitFor(() => {
      expect(container.querySelectorAll('[role="listitem"] button')[1]?.getAttribute('data-kbd-cursor')).toBe('true')
    })
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'ㅏ', code: 'KeyK', bubbles: true, cancelable: true }))
    await vi.waitFor(() => {
      expect(container.querySelectorAll('[role="listitem"] button')[0]?.getAttribute('data-kbd-cursor')).toBe('true')
    })
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'ㅓ', code: 'KeyJ', bubbles: true, cancelable: true }))
    await vi.waitFor(() => {
      expect(container.querySelectorAll('[role="listitem"] button')[1]?.getAttribute('data-kbd-cursor')).toBe('true')
    })

    // Enter on an interactive control must NOT be hijacked.
    const tabBtn = document.createElement('div')
    tabBtn.setAttribute('role', 'tab')
    container.appendChild(tabBtn)
    const tabEnter = new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true })
    tabBtn.dispatchEvent(tabEnter)
    expect(tabEnter.defaultPrevented).toBe(false)
    expect(container.querySelectorAll('[role="listitem"] button')[1]?.getAttribute('aria-current')).toBeNull()
    tabBtn.remove()

    // Enter on non-interactive body selects keeper.second.
    document.body.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }))
    await vi.waitFor(() => {
      expect(container.querySelectorAll('[role="listitem"] button')[1]?.getAttribute('aria-current')).toBe('true')
    })
  })

  it('clears search then blurs on Escape, ignoring IME composing Escape', async () => {
    serve([prompt('keeper.alpha'), prompt('keeper.beta')], () => jsonResponse({}))
    mount()
    await vi.waitFor(() => expect(listKeys()).toEqual(['keeper.alpha', 'keeper.beta']))

    const searchInput = container.querySelector<HTMLInputElement>('input[type="search"][data-shortcut-search="true"][aria-label="프롬프트 찾기"]')!
    searchInput.focus()
    searchInput.value = 'beta'
    searchInput.dispatchEvent(new Event('input', { bubbles: true }))
    await vi.waitFor(() => expect(listKeys()).toEqual(['keeper.beta']))

    // IME composing Escape must not clear or blur.
    searchInput.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', isComposing: true, bubbles: true, cancelable: true }))
    await flushUi()
    expect(searchInput.value).toBe('beta')
    expect(document.activeElement).toBe(searchInput)

    // First Escape clears the query and keeps focus.
    searchInput.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))
    await vi.waitFor(() => expect(listKeys()).toEqual(['keeper.alpha', 'keeper.beta']))
    expect(searchInput.value).toBe('')
    expect(document.activeElement).toBe(searchInput)

    // Second Escape blurs the search input.
    searchInput.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))
    await flushUi()
    expect(document.activeElement).not.toBe(searchInput)
  })

  it('surfaces issue, moved, missing, and drafted fragment prompts via prompts-attention-only', async () => {
    serve([
      prompt('keeper.clean'),
      savedPrompt('keeper.moved', 'v', { defaultMoved: true }),
      prompt('keeper.world.issue_fragment', {
        operatorSurface: 'FRAGMENT',
        authoringIssues: [{ field: 'operator_surface', value: 'bad', sourceFile: 'keeper.md' }],
      }),
      prompt('keeper.world.draft_fragment', { operatorSurface: 'FRAGMENT' }),
      prompt('keeper.world.missing_fragment', { operatorSurface: 'FRAGMENT', source: 'MISSING', effective: '', fileValue: null }),
      prompt('keeper.world.clean_fragment', { operatorSurface: 'FRAGMENT' }),
    ], () => jsonResponse({}))
    mount()
    await vi.waitFor(() => expect(listKeys()).toEqual(['keeper.clean', 'keeper.moved']))

    const attentionBtn = container.querySelector<HTMLButtonElement>('[data-testid="prompts-attention-only"]')!
    expect(attentionBtn.textContent?.trim()).toBe('확인할 것 3')
    expect(attentionBtn.getAttribute('aria-pressed')).toBe('false')

    // Show fragments briefly to create a draft on keeper.world.draft_fragment, then hide fragments again.
    const fragmentToggle = container.querySelector<HTMLInputElement>('input[type="checkbox"]')!
    fragmentToggle.click()
    await pick('keeper.world.draft_fragment')
    await type('unsaved fragment draft')
    expect(attentionBtn.textContent?.trim()).toBe('확인할 것 4')
    fragmentToggle.click()
    await vi.waitFor(() => expect(listKeys()).toEqual(['keeper.clean', 'keeper.moved']))

    // Enabling attention-only automatically surfaces matching fragments even while fragments toggle is off.
    attentionBtn.click()
    await vi.waitFor(() => {
      expect(listKeys()).toEqual([
        'keeper.moved',
        'keeper.world.issue_fragment',
        'keeper.world.draft_fragment',
        'keeper.world.missing_fragment',
      ])
    })
    expect(attentionBtn.getAttribute('aria-pressed')).toBe('true')

    // Toggling off restores the default primary-only list.
    attentionBtn.click()
    await vi.waitFor(() => expect(listKeys()).toEqual(['keeper.clean', 'keeper.moved']))
    expect(attentionBtn.getAttribute('aria-pressed')).toBe('false')
  })

  it('moves the keyboard cursor to first/last prompt with unmodified Home and End', async () => {
    serve([prompt('keeper.first'), prompt('keeper.middle'), prompt('keeper.last')], () => jsonResponse({}))
    mount()
    await vi.waitFor(() => expect(listKeys()).toEqual(['keeper.first', 'keeper.middle', 'keeper.last']))

    const buttons = () => Array.from(container.querySelectorAll<HTMLButtonElement>('[role="listitem"] button'))

    // End jumps to the last item.
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'End', bubbles: true, cancelable: true }))
    await vi.waitFor(() => expect(buttons()[2]?.getAttribute('data-kbd-cursor')).toBe('true'))

    // Home jumps back to the first item.
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Home', bubbles: true, cancelable: true }))
    await vi.waitFor(() => expect(buttons()[0]?.getAttribute('data-kbd-cursor')).toBe('true'))
    expect(buttons()[2]?.getAttribute('data-kbd-cursor')).toBeNull()

    // Modified Home/End and editable Home/End must be ignored.
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'End', shiftKey: true, bubbles: true, cancelable: true }))
    await flushUi()
    expect(buttons()[0]?.getAttribute('data-kbd-cursor')).toBe('true')

    const searchInput = container.querySelector<HTMLInputElement>('input[type="search"][data-shortcut-search="true"]')!
    searchInput.focus()
    searchInput.dispatchEvent(new KeyboardEvent('keydown', { key: 'End', bubbles: true, cancelable: true }))
    await flushUi()
    expect(buttons()[0]?.getAttribute('data-kbd-cursor')).toBe('true')
    searchInput.blur()
  })
})
