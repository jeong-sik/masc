/** One request against one editor base. A proposal can only replace the
 * connections on that same base. The rack owns the draft and all writes. */
import { useEffect, useRef, useState, type ChangeEvent, type SyntheticEvent } from 'react'
import { isEpochCurrent } from '../../core/auth'
import { html } from '../../lib/html'
import { PATCH_SLUG_MAX_LEN, validatePatchSlug } from '../../lib/patchbay-slug'
import { useFocusScope } from '../../lib/use-focus-scope'
import { useOneWrite } from '../../lib/use-request'
import { ROUTE } from '../../routes/paths'
import { openScreenLabel } from '../../routes/screen-name'
import type { GoalItem } from '../work/types'
import { useDialogWhileMounted } from './patchbay-dialog'
import { samePatchAuthority } from './patchbay-edit-rights'
import { createEmptyPatch, nextUniqueSlug, renderPatchToml, type PatchbayPatch } from './patchbay-model'
import { goalPlan, readCheckedPlan, type CheckedPlan } from './patchbay-plan'
import { ConnectionChanges } from './patchbay-plan-diff'
import type { PatchPlanner, PlanRuntime } from './patchbay-plan-wire'
import { currentPatchEdit } from './patchbay-rack-writes'
import type { PatchbayTransport } from './patchbay-relay'
import { useEpochAdvance } from './patchbay-webhook-inventory'

export interface PlanActionProps {
  readonly account: string
  readonly epoch: number
  readonly draft: PatchbayPatch | null
  readonly isNew: boolean
  readonly stored: PatchbayPatch | null
  readonly groups: ReadonlyMap<string, string>
  readonly goals: readonly GoalItem[]
  readonly taken: readonly string[]
  readonly planner: PatchPlanner
  readonly view: NonNullable<PatchbayTransport['viewDraft']>
  readonly disabled: boolean
  readonly onOpen: () => void
  readonly apply: (patch: PatchbayPatch) => void
}

type Turn =
  | { readonly step: 'write' }
  | { readonly step: 'reply'; readonly message: string }
  | { readonly step: 'error'; readonly message: string }
  | { readonly step: 'review'; readonly change: CheckedPlan }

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
  // The rack owns the lifetime of the input. A runtime or an answer belongs to one opening only.
  const paused = useRef<PlanInput | null>(null)
  const [initial, setInitial] = useState<PlanInput | null>(null)
  const close = (input: PlanInput | null) => {
    paused.current = input
    setInitial(null)
  }
  useEpochAdvance(props.epoch, () => close(null))
  useEffect(() => {
    if (paused.current && !stillEditing(paused.current.origin, props)) paused.current = null
  })
  const open = () => {
    if (props.disabled || !isEpochCurrent(props.epoch)) return
    props.onOpen()
    const saved = paused.current
    setInitial(saved && stillEditing(saved.origin, props) ? saved : {
      id: props.draft?.id ?? nextUniqueSlug('patch', props.taken), text: '', origin: planOrigin(props),
    })
    paused.current = null
  }
  return html`
    <button type="button" className="pb-btn" ref=${trigger} aria-haspopup="dialog"
      data-testid="pb-plan-open" disabled=${props.disabled}
      onClick=${open}>계획서로 연결</button>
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
  useFocusScope({ containerRef: panel, active: true, initialFocus: 'container', restoreFocus: false })
  const fileInput = useRef<HTMLInputElement>(null)
  const [id, setId] = useState(props.initial.id)
  const { origin } = props.initial
  const [text, setText] = useState(props.initial.text)
  const [choices, setChoices] = useState<Choices>({ status: 'loading' })
  const [reading, readAgain] = useState(0)
  const [runtimeId, choose] = useState('')
  const [turn, show] = useState<Turn>({ step: 'write' })
  const operation = useOneWrite<'ask' | 'file'>()
  const request = useRef<AbortController | null>(null)
  useEffect(() => () => request.current?.abort(), [])
  useEffect(() => {
    const controller = new AbortController()
    void planner.choices(account, controller.signal).then((res) => {
      if (controller.signal.aborted || !isEpochCurrent(epoch)) return
      setChoices(res.ok ? { status: 'ready', options: res.value } : { status: 'failed', message: res.error.message })
    })
    return () => controller.abort()
  }, [account, epoch, planner, reading])

  const runtime = choices.status === 'ready'
    ? choices.options.find((option) => option.id === runtimeId && option.availability === 'available') : undefined
  const stale = !stillEditing(origin, props)
  const problem = !validatePatchSlug(id) ? `패치 ID는 영문 소문자와 숫자로 ${PATCH_SLUG_MAX_LEN}자까지 씁니다. 하이픈은 글자 사이에 하나씩만 넣습니다.`
    : stale ? '원본 또는 초안이 바뀌었습니다. 계획을 복사한 뒤 최신 버전에서 다시 열어 주세요.'
      : origin.creating && props.taken.includes(id) ? '이미 쓰는 패치 ID입니다.'
        : props.disabled ? '열려 있는 편집을 먼저 마쳐 주세요.' : null
  const busy = operation.running !== null
  const reviewing = turn.step === 'review'
  const canAsk = !busy && !problem && !!runtime && !!text.trim()

  const write = (next: string) => {
    setText(next)
    show({ step: 'write' })
  }
  const append = (addition: string) => write(text ? `${text}\n\n${addition}` : addition)
  const readFile = (file: File) => operation.run('file', async (wanted) => {
    try {
      const content = await file.text()
      if (wanted()) append(content)
    } catch {
      if (wanted()) show({ step: 'error', message: '파일을 읽지 못했습니다. 계획을 직접 붙여넣어 주세요.' })
    }
  })

  const ask = () => {
    if (!canAsk || !runtime || !isEpochCurrent(epoch)) return
    const original = draft ?? createEmptyPatch(id)
    const base = origin.creating ? { ...original, enabled: false } : original
    void operation.run('ask', async (wanted) => {
      const controller = new AbortController()
      request.current = controller
      show({ step: 'write' })
      try {
        const answer = await planner.ask(account, {
          runtimeId: runtime.id, patchId: base.id, plan: text,
          draftToml: renderPatchToml(base), expectedRevision: origin.revision,
        }, controller.signal)
        if (!wanted()) return
        if (!answer.ok) {
          show({ step: 'error', message: answer.error.message })
        } else if (answer.value.kind === 'reply') {
          show({ step: 'reply', message: answer.value.message })
        } else {
          const checked = await readCheckedPlan(props.view, base, answer.value, controller.signal)
          if (wanted()) show(checked.ok ? { step: 'review', change: checked.value } : { step: 'error', message: checked.error })
        }
        if (wanted()) panel.current?.focus({ preventScroll: true })
      } catch {
        if (wanted()) show({ step: 'error', message: '제안을 확인할 수 없습니다. 입력한 계획은 그대로 남아 있습니다.' })
      } finally {
        if (request.current === controller) request.current = null
      }
    })
  }

  const pause = () => close(!stale && isEpochCurrent(epoch) && text.trim() ? { id, text, origin } : null)
  const apply = () => {
    if (turn.step !== 'review' || problem || operation.inFlight() || !isEpochCurrent(epoch)) return
    props.apply(turn.change.patch)
    close(null)
  }

  return html`
    <dialog ref=${dialog} className="pb-sheet-backdrop" aria-label="계획서로 연결"
      onCancel=${(event: SyntheticEvent) => { event.preventDefault(); pause() }}>
      <div className="pb-role-sheet pb-plan-sheet" ref=${panel} tabIndex=${-1}>
        <header>
          <h2 className="pb-sheet-title">계획서로 연결</h2>
          <button className="pb-btn" type="button" onClick=${pause}>닫기</button>
        </header>
        <div className="pb-plan-step" aria-label="진행 순서">
          <span aria-current=${!reviewing ? 'step' : undefined}>1 계획 입력</span> →
          <span aria-current=${reviewing ? 'step' : undefined}>2 연결 검토</span> →
          <span>3 랙에서 저장</span>
        </div>
        ${turn.step === 'review' ? html`
          <div role="status">
            <strong>${turn.change.patch.name} · 추가 ${turn.change.added.length}개 · 제거 ${turn.change.removed.length}개</strong>
            <p className="pb-plan-note">${origin.creating ? '처음 저장할 패치' : '편집 중인 패치'} · ${runtime?.model}</p>
          </div>
          <section aria-label="모델의 설명">
            <strong>모델의 설명</strong>
            <p className="pb-plan-answer">${turn.change.explanation}</p>
          </section>
          ${turn.change.note && html`
            <section aria-label="모델의 추가 답변">
              <strong>추가 답변</strong>
              <p className="pb-plan-answer">${turn.change.note}</p>
            </section>
          `}
          <${ConnectionChanges} before=${draft ?? turn.change.patch} ...${turn.change} groups=${groups} />
          <p className="pb-plan-note">${turn.change.patch.enabled
            ? '켜진 초안입니다. 저장하면 이후 신호부터 변경한 연결을 사용합니다.'
            : '꺼진 초안입니다. 신호를 받으려면 랙에서 켜고 저장하세요.'}</p>
          ${turn.change.activationBlocked && html`
            <p role="alert">지금 켤 수 없습니다. ${turn.change.activationBlocked}</p>
          `}
          <details>
            <summary>보낸 계획과 실행 정보 보기</summary>
            <p className="pb-plan-answer">${text}</p>
            ${runtime && html`<p>런타임 ID <code>${runtime.id}</code></p>`}
            ${origin.revision && html`<p>편집 기준 버전 <code>${origin.revision}</code></p>`}
          </details>
        ` : html`
          <div className="pb-plan-fields">
            ${draft === null ? html`
              <label>새 패치 ID
                <input value=${id} disabled=${busy}
                  onChange=${(event: ChangeEvent<HTMLInputElement>) => { setId(event.currentTarget.value); show({ step: 'write' }) }} />
              </label>
            ` : html`<p>편집 중인 패치 · <strong>${draft.name || draft.id}</strong></p>`}
            <label>작업 계획서
              <textarea rows="6" disabled=${busy} value=${text}
                placeholder="어떤 일이 생기면 누가 무엇을 받아야 하나요? 예를 들어 작업이 제출되면 리뷰 그룹에서 한 명에게 전달해 주세요."
                onChange=${(event: ChangeEvent<HTMLTextAreaElement>) => write(event.currentTarget.value)} />
            </label>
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
                      onChange=${(event: ChangeEvent<HTMLSelectElement>) => { choose(event.currentTarget.value); show({ step: 'write' }) }}>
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
                    <details className="pb-plan-note">
                      <summary>선택한 런타임 ID 확인</summary>
                      <code>${runtime.id}</code>
                    </details>
                  `}
                `}
                ${!choices.options.some((option) => option.availability === 'available') && html`
                  <p>사용할 수 있는 개인 런타임이 없습니다. 도구 격리를 지원하는 계정을 연결하고 목록을 다시 읽어 주세요.
                    <a className="pb-btn" href=${'#' + ROUTE.accountProviders}>${openScreenLabel(ROUTE.accountProviders)}</a>
                  </p>
                `}
              `}
            ${choices.status !== 'loading' && !runtime && html`
              <button type="button" className="pb-btn" disabled=${busy}
                onClick=${() => { setChoices({ status: 'loading' }); choose(''); readAgain(reading + 1) }}>런타임 다시 읽기</button>
            `}
            <p className="pb-plan-note">제안받기를 누르면 선택한 계정의 모델에 계획서와 현재 연결을 보냅니다.
              모델은 사용자가 볼 수 있는 모듈과 잭을 조회할 수 있습니다. 계정 사용량이 발생합니다.</p>
          </div>
          ${turn.step === 'reply' && html`<p className="pb-plan-answer" role="status">${turn.message}</p>`}
          ${turn.step === 'error' && html`<p role="alert">${turn.message}</p>`}
          ${operation.running === 'ask' && html`<p role="status">연결을 검토하고 있습니다. 닫아도 이미 보낸 요청은 계속될 수 있습니다.</p>`}
        `}
        ${problem && html`<p role="alert">${problem}</p>`}
        <footer>
          ${reviewing ? html`
            <button type="button" className="pb-btn" onClick=${() => show(turn.step === 'review' && turn.change.note
              ? { step: 'reply', message: turn.change.note } : { step: 'write' })}>계획 수정</button>
            <button type="button" className="pb-btn pb-btn--primary" disabled=${!!problem || busy}
              onClick=${apply}>초안에 반영</button>
          ` : html`
            <button type="button" className="pb-btn pb-btn--primary" disabled=${!canAsk} onClick=${ask}>
              ${operation.running === 'ask' ? '제안 확인 중…' : '연결 제안받기'}
            </button>
          `}
        </footer>
      </div>
    </dialog>
  `
}
