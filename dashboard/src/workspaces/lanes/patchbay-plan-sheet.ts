/** Each conversation is tied to one editor base and personal runtime.
 * The rack owns the draft and all writes. */
import { Sparkles } from 'lucide-react'
import { useEffect, useRef, useState, type ChangeEvent, type KeyboardEvent as ReactKeyboardEvent, type SyntheticEvent } from 'react'
import { isEpochCurrent } from '../../core/auth'
import { accessLost, type ApiError } from '../../core/transport'
import { html } from '../../lib/html'
import { isDismissEscape } from '../../lib/keyboard'
import { PATCH_SLUG_MAX_LEN, validatePatchSlug } from '../../lib/patchbay-slug'
import { useFocusScope } from '../../lib/use-focus-scope'
import { useOneWrite } from '../../lib/use-request'
import { ROUTE } from '../../routes/paths'
import { openScreenLabel } from '../../routes/screen-name'
import type { GoalItem } from '../work/types'
import { useDialogWhileMounted } from './patchbay-dialog'
import { currentPatchEdit, samePatchAuthority } from './patchbay-edit-rights'
import { createEmptyPatch, nextUniqueSlug, renderPatchToml, type PatchbayPatch } from '../../patchbay/patchbay-model'
import { goalPlan, readCheckedPlan } from './patchbay-plan'
import type { TrialCatalog } from './patchbay-trial-input'
import { PlanSelection } from './patchbay-plan-selection'
import {
  continuation, PlanConversation, revisit, writtenPlan,
  type Conversation, type PlanPage, type PlanSuggestion, type PlanTurn,
} from './patchbay-plan-conversation'
import type { PatchPlanner, PlanRuntime } from '../../api/patchbay-plan-wire'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import { useEpochAdvance } from '../../lib/use-epoch-advance'

export interface PlanActionProps {
  readonly account: string
  readonly epoch: number
  readonly draft: PatchbayPatch | null
  readonly isNew: boolean
  readonly stored: PatchbayPatch | null
  readonly groups: ReadonlyMap<string, string>
  readonly goals: readonly GoalItem[]
  readonly catalog: TrialCatalog
  readonly taken: readonly string[]
  readonly planner: PatchPlanner
  readonly view: NonNullable<PatchbayTransport['viewDraft']>
  readonly disabled: boolean
  readonly onOpen: () => void
  readonly apply: (patch: PatchbayPatch) => void
}

type Choices =
  | { readonly status: 'loading' }
  | { readonly status: 'failed'; readonly message: string }
  | { readonly status: 'ready'; readonly options: readonly PlanRuntime[] }

/** The rack can follow an equivalent clone on each live announcement.
 * The open sheet and the paused input must agree on what is still the same edit. */
function planOrigin({ account, epoch, draft, isNew, stored }: PlanActionProps) {
  const edit = draft && currentPatchEdit(draft, isNew, stored)
  return {
    account, epoch, toml: draft ? renderPatchToml(draft) : null,
    revision: edit?.revision ?? null, creating: !draft || edit?.creating === true, base: edit?.base,
  }
}

function stillEditing(origin: ReturnType<typeof planOrigin>, props: PlanActionProps): boolean {
  if (origin.account !== props.account || origin.epoch !== props.epoch) return false
  const { draft, isNew, stored } = props
  if (!draft) return origin.toml === null
  const edit = currentPatchEdit(draft, isNew, stored)
  if (!edit || edit.creating !== origin.creating || (edit.revision ?? null) !== origin.revision) return false
  if (!edit.creating && (!edit.base || !origin.base || !samePatchAuthority(origin.base, edit.base))) return false
  return origin.toml === renderPatchToml(draft)
}

interface PlanInput {
  readonly origin: ReturnType<typeof planOrigin>
  readonly id: string
  readonly text: string
}

export function PatchPlanAction(props: PlanActionProps) {
  const trigger = useRef<HTMLButtonElement>(null)
  const [paused, setPaused] = useState<PlanInput | null>(null)
  const [initial, setInitial] = useState<PlanInput | null>(null)
  const close = (input: PlanInput | null) => {
    setPaused(input)
    setInitial(null)
  }
  useEpochAdvance(props.epoch, () => close(null))
  const saved = paused && stillEditing(paused.origin, props) ? paused : null
  useEffect(() => {
    if (paused && !saved) setPaused(null)
  }, [paused, saved])
  const open = () => {
    if (props.disabled || !isEpochCurrent(props.epoch)) return
    props.onOpen()
    setInitial(saved ?? {
      id: props.draft?.id ?? nextUniqueSlug('patch', props.taken), text: '', origin: planOrigin(props),
    })
    setPaused(null)
  }
  const empty = !props.draft?.cables.length
  return html`
    <button type="button" className=${empty ? 'pb-btn pb-btn--primary' : 'pb-btn'} ref=${trigger}
      aria-haspopup="dialog" data-testid="pb-plan-open" disabled=${props.disabled} onClick=${open}>
      <${Sparkles} size=${15} aria-hidden="true" />
      ${saved ? 'AI 계획 이어쓰기' : 'AI로 연결'}
    </button>
    ${!props.draft && !saved && html`<span className="pb-plan-hint">계획을 쓰거나 파일을 넣어 연결을 제안받으세요.</span>`}
    ${initial && html`<${PlanSheet} ...${props} initial=${initial} close=${close} focusAfter=${() => trigger.current} />`}
  `
}

interface SheetProps extends PlanActionProps {
  readonly initial: PlanInput
  readonly close: (input: PlanInput | null) => void
  readonly focusAfter: () => HTMLElement | null
}

function PlanSheet(props: SheetProps) {
  const { account, planner, epoch, close, draft, goals, groups } = props
  const dialog = useDialogWhileMounted(props.focusAfter)
  const panel = useRef<HTMLDivElement>(null)
  const content = useRef<HTMLDivElement>(null)
  useFocusScope({ containerRef: panel, active: true, initialFocus: 'container', restoreFocus: false })
  const fileInput = useRef<HTMLInputElement>(null)
  const [id, setId] = useState(props.initial.id)
  const { origin } = props.initial
  const [text, setText] = useState(props.initial.text)
  const [choices, setChoices] = useState<Choices>({ status: 'loading' })
  const [reading, readAgain] = useState(0)
  const [runtimeId, choose] = useState('')
  const [conversation, setConversation] = useState<Conversation>({ turns: [], later: [] })
  const { turns, later } = conversation
  const [page, show] = useState<PlanPage>('review')
  const [error, setError] = useState<string | null>(null)
  const [invalidated, setInvalidated] = useState(false)
  const [takenId, setTakenId] = useState<string | null>(null)
  const last = turns.at(-1)
  const inConversation = last !== undefined
  const operation = useOneWrite<'ask' | 'file'>()
  const request = useRef<AbortController | null>(null)
  useEffect(() => () => request.current?.abort(), [])
  useEffect(() => {
    // The open conversation stays on the account that received the first
    // request. Changing accounts requires a new, user-only plan.
    if (inConversation) return
    const controller = new AbortController()
    void planner.choices(account, controller.signal).then((res) => {
      if (controller.signal.aborted || !isEpochCurrent(epoch)) return
      setChoices(res.ok ? { status: 'ready', options: res.value } : { status: 'failed', message: res.error.message })
    })
    return () => controller.abort()
  }, [account, epoch, planner, reading, inConversation])

  const runtime = choices.status === 'ready'
    ? choices.options.find((option) => option.id === runtimeId && option.availability === 'available') : undefined
  const stale = invalidated || !stillEditing(origin, props)
  const { drop } = operation
  useEffect(() => {
    if (!stale) return
    setInvalidated(true)
    request.current?.abort()
    drop()
  }, [stale, drop])
  useEffect(() => {
    if (!panel.current) return
    if (content.current) content.current.scrollTop = 0
    panel.current.focus({ preventScroll: true })
  }, [turns, page])
  const problem = !validatePatchSlug(id) ? `패치 ID는 영문 소문자와 숫자로 ${PATCH_SLUG_MAX_LEN}자까지 씁니다. 하이픈은 글자 사이에 하나씩만 넣습니다.`
    : stale ? '원본 또는 초안이 바뀌었습니다. 계획을 복사한 뒤 최신 버전에서 다시 열어 주세요.'
      : origin.creating && (props.taken.includes(id) || takenId === id) ? '이미 쓰는 패치 ID입니다.'
        : props.disabled ? '열려 있는 편집을 먼저 마쳐 주세요.' : null
  const busy = operation.running !== null
  const reviewing = last?.kind === 'proposed'
  const canAsk = page === 'review' && !busy && !problem && !!runtime && !!text.trim()

  const write = (next: string) => {
    setText(next)
    setError(null)
  }
  const ownText = () => writtenPlan([...turns, ...later], text)
  const resetConversation = () => {
    write(ownText())
    show('review')
    setConversation({ turns: [], later: [] })
    choose('')
  }
  const reject = (failure: string | ApiError) => {
    if (typeof failure === 'string') return setError(failure)
    // The server may already know of a revocation or conflicting save
    // before the rack gets its next notification. Forget the old proposal.
    if (failure.kind === 'conflict_cas') {
      resetConversation()
      if (draft === null) setTakenId(id)
      else setInvalidated(true)
      return
    }
    if (accessLost(failure)) {
      resetConversation()
      setChoices({ status: 'loading' })
      readAgain(reading + 1)
    }
    setError(failure.message)
  }
  const resume = (turn: PlanSuggestion) => {
    if (operation.inFlight() || text.trim() || stale) return
    show('review')
    setConversation(revisit(conversation, turn))
    write('')
  }
  const returnToLatest = () => {
    if (operation.inFlight() || stale) return
    setConversation({ turns: [...turns, ...later], later: [] })
    setError(null)
  }
  const accept = (turn: PlanTurn) => {
    setConversation({ turns: [...turns, turn], later: [] })
    // A dropped provisional route can be invisible in the cumulative edit.
    // Show that comparison before returning to the full change on apply.
    if (turn.kind === 'proposed' && turn.change.sincePrevious?.removed.length) show('difference')
    setText('')
  }
  const append = (addition: string) => write(text ? `${text}\n\n${addition}` : addition)
  const readFile = (file: File) => operation.run('file', async (wanted) => {
    try {
      const content = await file.text()
      if (wanted()) append(content)
    } catch {
      if (wanted()) setError('파일을 읽지 못했습니다. 계획을 직접 붙여넣어 주세요.')
    }
  })

  const ask = () => {
    if (!canAsk || !runtime || !isEpochCurrent(epoch)) return
    const original = draft ?? createEmptyPatch(id)
    const base = origin.creating ? { ...original, enabled: false } : original
    void operation.run('ask', async (wanted) => {
      const controller = new AbortController()
      request.current = controller
      setError(null)
      try {
        const { previous, followUp } = continuation(turns)
        const answer = await planner.ask(account, {
          runtimeId: runtime.id, patchId: base.id, plan: text,
          draftToml: renderPatchToml(base), expectedRevision: origin.revision,
          ...(followUp && { followUp }),
        }, controller.signal)
        if (!wanted()) return
        if (!answer.ok) {
          reject(answer.error)
          return
        } else if (answer.value.kind === 'restored' && !previous) {
          reject('취소할 제안이 없습니다. 작성한 글은 남아 있습니다.')
        } else if (answer.value.kind !== 'proposed') {
          accept({ request: text, ...answer.value })
        } else {
          const checked = await readCheckedPlan(props.view, base, answer.value, previous, controller.signal)
          if (!wanted()) return
          if (!checked.ok) {
            reject(checked.error)
            return
          }
          accept({ request: text, kind: 'proposed', change: checked.value })
        }
      } catch {
        if (wanted()) setError('제안을 확인할 수 없습니다. 입력한 글을 확인하고 다시 요청하세요.')
      } finally {
        if (request.current === controller) request.current = null
      }
    })
  }

  const pause = () => {
    const written = ownText()
    close(!stale && isEpochCurrent(epoch) && written ? { id, text: written, origin } : null)
  }
  const apply = (patch: PatchbayPatch) => {
    if ((page !== 'review' && page !== 'selection') || !reviewing || text.trim() || problem
      || operation.inFlight() || !isEpochCurrent(epoch)) return
    props.apply(patch)
    close(null)
  }

  const onKeyDown = (event: ReactKeyboardEvent<HTMLDialogElement>) => {
    if (!isDismissEscape(event)) return
    event.stopPropagation()
    event.preventDefault()
    if (!event.repeat) pause()
  }

  return html`
    <dialog ref=${dialog} className="pb-sheet-backdrop" role="dialog" aria-modal="true" aria-label="AI로 연결"
      onKeyDown=${onKeyDown}
      onCancel=${(event: SyntheticEvent) => { event.preventDefault(); pause() }}>
      <div className="pb-role-sheet pb-plan-sheet" ref=${panel} tabIndex=${-1}>
        <header>
          <div>
            <h2 className="pb-sheet-title">${page === 'history' ? '대화 기록' : page === 'difference' ? '이번 수정'
              : page === 'selection' ? '계획 대조' : 'AI로 연결'}</h2>
            <div className="pb-plan-step" aria-label="진행 순서">
              <span aria-current=${!last ? 'step' : undefined}>1 계획</span> →
              <span aria-current=${last ? 'step' : undefined}>2 검토</span> →
              <span>3 저장</span>
            </div>
          </div>
          <button className="pb-btn" type="button" onClick=${pause}>닫기</button>
        </header>
        ${page === 'selection' && reviewing && runtime ? html`
          <${PlanSelection} plan=${last.change} account=${account} runtimeId=${runtime.id}
            revision=${origin.revision} groups=${groups} catalog=${props.catalog} goals=${goals}
            planner=${planner} view=${props.view} problem=${problem} writing=${!!text.trim()}
            reject=${reject} cancel=${() => show('review')} apply=${apply}
            reuse=${(line: string) => { append(line); show('review') }} />
        ` : html`
        <div ref=${content} className="pb-plan-body"><div className="pb-plan-flow">
          ${last && runtime ? html`
            <${PlanConversation} turns=${turns} draft=${draft} groups=${groups}
              runtime=${runtime} revision=${origin.revision} disabled=${busy || stale} writing=${!!text.trim()}
              page=${page} open=${show} resume=${resume} returnToLatest=${later.length ? returnToLatest : null} />
            ${page === 'review' && html`
              <label className="pb-plan-follow-up">답변 또는 수정 요청
                <textarea rows="2" value=${text} disabled=${busy || stale}
                  placeholder=${reviewing ? '바꾸거나 덧붙일 내용을 적어 주세요.' : '확인할 내용을 여기에 답해 주세요.'}
                  onChange=${(event: ChangeEvent<HTMLTextAreaElement>) => write(event.currentTarget.value)} />
              </label>
            `}
          ` : html`
            <div className="pb-plan-fields">
              ${draft === null ? html`
                <label>새 패치 ID
                  <input value=${id} disabled=${busy}
                    onChange=${(event: ChangeEvent<HTMLInputElement>) => { setId(event.currentTarget.value); setError(null) }} />
                </label>
              ` : html`<p>편집 중인 패치 · <strong>${draft.name || draft.id}</strong></p>`}
              <label>작업 계획서
                <textarea rows="4" disabled=${busy} value=${text}
                  placeholder=${'작업을 제출하면 리뷰 그룹에서 한 명에게 전달해 주세요.\n완료하면 담당자에게 알려 주세요.'}
                  onChange=${(event: ChangeEvent<HTMLTextAreaElement>) => write(event.currentTarget.value)} />
              </label>
              <p className="pb-plan-note">요청을 한 줄씩 쓰면 연결별로 근거를 확인하기 쉽습니다.</p>
              <div className="pb-plan-sources">
                <button className="pb-btn" type="button" disabled=${busy}
                  onClick=${() => fileInput.current?.click()}>텍스트 파일 추가</button>
                <input type="file" accept=".txt,.md,text/plain,text/markdown" hidden ref=${fileInput}
                  onChange=${(event: ChangeEvent<HTMLInputElement>) => {
                    const file = event.currentTarget.files?.[0]
                    event.currentTarget.value = ''
                    if (file) void readFile(file)
                  }} />
                ${goals.length > 0 && html`
                  <select aria-label="Goal의 기준과 절차 추가" value="" disabled=${busy}
                    onChange=${(event: ChangeEvent<HTMLSelectElement>) => {
                      const goal = goals.find((item) => item.id === event.currentTarget.value)
                      if (goal) append(goalPlan(goal))
                    }}>
                    <option value="" disabled>Goal의 기준과 절차 추가</option>
                    ${goals.map((goal) => html`<option key=${goal.id} value=${goal.id}>${goal.title} · ${goal.id}</option>`)}
                  </select>
                `}
              </div>
              ${choices.status === 'loading' ? html`<p role="status">내 런타임을 확인하고 있습니다.</p>`
                : choices.status === 'failed' ? html`<p role="alert">${choices.message}</p>` : html`
                  ${choices.options.length > 0 && html`
                    <label>내 런타임
                      <select value=${runtimeId} disabled=${busy}
                        onChange=${(event: ChangeEvent<HTMLSelectElement>) => { choose(event.currentTarget.value); setError(null) }}>
                        <option value="" disabled>실행할 계정을 선택하세요</option>
                        ${choices.options.map((option) => html`
                          <option key=${option.id} value=${option.id} disabled=${option.availability !== 'available'}>
                            ${option.model} · ${option.id}${option.availability === 'unsupported' ? ' · 도구 제한 미지원'
                              : option.availability === 'unavailable' ? ' · 사용 불가' : ''}
                          </option>
                        `)}
                      </select>
                    </label>
                    ${runtime && html`
                      <details className="pb-plan-note" onToggle=${({ currentTarget }: SyntheticEvent<HTMLDetailsElement>) => {
                        // Only the summary was in view before the identifier wrapped.
                        if (currentTarget.open) currentTarget.scrollIntoView({ block: 'nearest', inline: 'nearest' })
                      }}>
                        <summary>선택한 런타임 ID 확인</summary>
                        <code>${runtime.id}</code>
                      </details>
                    `}
                  `}
                  ${!choices.options.some((option) => option.availability === 'available') && html`
                    <p>사용할 수 있는 개인 런타임이 없습니다. 도구 격리를 지원하는 계정을 연결하고 목록을 다시 읽어 주세요.
                      <a className="pb-btn" href=${'#' + ROUTE.accountProviders} target="_blank" rel="noopener">${openScreenLabel(ROUTE.accountProviders)}</a>
                    </p>
                  `}
                `}
              ${choices.status !== 'loading' && !runtime && html`
                <button type="button" className="pb-btn" disabled=${busy}
                  onClick=${() => { setChoices({ status: 'loading' }); choose(''); readAgain(reading + 1) }}>런타임 다시 읽기</button>
              `}
            </div>
          `}
        </div></div>
        <footer>
          <div className="pb-plan-caption">
            ${error && html`<p role="alert">${error}</p>`}
            ${problem && html`<p role="alert">${problem}</p>`}
            ${operation.running === 'ask' ? html`<p role="status">연결을 검토하고 있습니다. 닫아도 이미 보낸 요청은 계속될 수 있습니다.</p>`
              : page === 'history' ? html`<p>내 글만 다시 편집하면 AI의 답과 제안을 지우고 계정을 다시 고릅니다.</p>`
                : page === 'difference' ? html`<p>초안에 반영할 모든 연결은 전체 변경에서 확인하세요.</p>`
                : reviewing && !text.trim() && !later.length
                  ? html`<p>전체 변경을 초안에 옮깁니다. 일부만 쓰려면 계획 대조에서 고르세요.</p>`
                : last && runtime ? html`<p>${later.length
                  ? '이 제안까지의 문답과 연결만 보냅니다. 새 답을 받으면 이 제안 뒤의 기존 대화는 지워집니다.'
                  : '이어서 요청하면 이 창의 문답과 연결을 보냅니다.'} ${runtime.model} 계정 사용량이 발생합니다.</p>`
                  : html`<p>선택한 모델에 계획서와 현재 연결을 보냅니다. 내게 보이는 모듈과 잭을 조회할 수 있으며 계정 사용량이 발생합니다.</p>`}
          </div>
          ${page === 'history' ? html`
            <button type="button" className="pb-btn" disabled=${busy || stale} onClick=${resetConversation}>내 글만 다시 편집</button>
            <button type="button" className="pb-btn pb-btn--primary" onClick=${() => show('review')}>검토로 돌아가기</button>
          ` : page === 'difference' ? html`
            <button type="button" className="pb-btn pb-btn--primary" onClick=${() => show('review')}>전체 변경 검토</button>
          ` : html`
            <button type="button" className=${reviewing && !text.trim() ? 'pb-btn' : 'pb-btn pb-btn--primary'}
              disabled=${!canAsk} onClick=${ask}>
              ${operation.running === 'ask' ? '제안 확인 중…' : !last ? '연결 제안받기' : error ? '다시 요청' : '이어서 요청'}
            </button>
            ${reviewing && html`
              <button type="button" className=${text.trim() ? 'pb-btn' : 'pb-btn pb-btn--primary'}
                disabled=${!!problem || busy || !!text.trim()} onClick=${() => apply(last.change.patch)}>초안에 반영</button>
            `}
          `}
        </footer>
        `}
      </div>
    </dialog>
  `
}
