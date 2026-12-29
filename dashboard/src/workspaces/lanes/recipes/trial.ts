import { useLayoutEffect, useRef, useState, type ChangeEvent } from 'react'
import type { PlanExample, Rehearse, Rehearsal } from '../../../api/patchbay-plan-wire'
import { html } from '../../../lib/html'
import { useLatestRead } from '../../../lib/use-request'
import { parseOutJack, shortJackLabel } from '../../../patchbay/patchbay-model'
import { trialInput } from '../patchbay-trial-input'
import { ExampleEvent } from './example-event'
import type { Ports } from './ports'
import { Endpoint } from './route-editor'
import { TrialReport } from './trial-results'
import { type Composition, type RecipientField, type Route } from './wiring'

interface ServerTrial {
  readonly kind: 'server'
  readonly account: string
  readonly rehearse: Rehearse
  readonly revision: string | null
}

export type TrialContext = ServerTrial | { readonly kind: 'example' }

/** Keep only the operator's inputs for a retry. Permission checks and
 * decisions come from the next request against the edited draft. */
export interface TrialInputs {
  readonly account: string
  readonly from: string
  readonly scope: string
  readonly keeper: string
  readonly goal: string
}

interface TrialProps {
  readonly trial: TrialContext
  readonly composition: Composition
  readonly routes: readonly Route[]
  readonly ports: Ports
  readonly append: boolean
  readonly scope: string
  readonly retry: TrialInputs | null
  readonly revise: (field: RecipientField, inputs: TrialInputs) => void
}

interface Selected {
  readonly retry: TrialInputs | null
  readonly revise: TrialProps['revise']
  readonly from: string
  readonly composition: Composition
  readonly ports: Ports
  readonly scope: string
}

// Concrete inputs to Patchbay_producer.example. A Keeper's check output
// alone cannot identify the group that ran the check.
function contextOf(source: string): PlanExample['context'] | null {
  const jack = parseOutJack(source)
  if (!jack) return null
  switch (jack.port.kind) {
    case 'task_created': case 'task_claimed': case 'task_started': case 'task_submitted': case 'task_done': case 'task_cancelled':
    case 'verdict_approved': case 'verdict_rejected': case 'verdict_stopped':
      return jack.owner.kind === 'domain' ? 'task' : 'work'
    case 'check_passed': case 'check_failed': case 'check_stopped': case 'check_invalid':
      return jack.owner.kind === 'group' ? 'check' : null
    case 'turn_closed': case 'approval_requested': case 'approval_approved': case 'approval_rejected':
      return jack.owner.kind === 'group' ? 'member' : 'fixed'
    case 'goal_event':
      return jack.owner.kind === 'domain' ? 'goal' : 'fixed'
    case 'group_all_idle': case 'tool_succeeded': case 'tool_failed':
    case 'addon_action_completed': case 'addon_output': case 'board_event':
      return 'fixed'
    default: return null
  }
}

function ServerEvent({ trial, from, scope, ports, composition, revision, context, retry, revise }: Selected & {
  readonly trial: ServerTrial
  readonly context: PlanExample['context']
  readonly revision: string | null
}) {
  const { drop, loading, run } = useLatestRead()
  const { owner, kind, workspaceVerdict, note, sampleFor } = trialInput(from)
  const turn = kind === 'turn_closed'
  const canScope = context === 'task' || context === 'check' || context === 'work'
  const requiredActor = context === 'check' || context === 'member' || context === 'work'
  const fixedWorker = context === 'work' && owner?.kind === 'keeper' ? owner.name : null
  const [keeper, setKeeper] = useState(fixedWorker ?? retry?.keeper ?? '')
  const [goal, setGoal] = useState(retry && retry.scope === scope ? retry.goal : canScope ? scope : '')
  const [answer, setAnswer] = useState<Rehearsal | null>(null)
  const [error, report] = useState<string | null>(null)
  const { patch } = composition
  const members = (context === 'member' || context === 'work') && owner?.kind === 'group'
    ? ports.groups.find(g => g.id === owner.id)?.members ?? [] : null
  const choices = ports.keepers.filter(name => !members || members.some(m => m.name === name))
  const missing = keeper ? !choices.includes(keeper) : requiredActor
  const complete = !missing && (goal ? ports.goals.has(goal) : context !== 'goal')
  const people = choices.map(value => ({ value, label: value }))
  const keeperLabel = workspaceVerdict || context === 'work' ? '작업한 Keeper'
    : context === 'member' ? turn ? '턴을 마친 그룹 멤버' : '승인을 요청한 그룹 멤버'
    : context === 'check' ? '검사를 시작한 Keeper' : '사건 작성자'
  const clear = () => { drop(); setAnswer(null); report(null) }
  const test = () => {
    if (loading || !complete) return
    clear()
    void run(async (signal, wanted) => {
      try {
        const res = await trial.rehearse(trial.account, {
          patchId: patch.id, expectedRevision: revision, draftToml: patch.toml, context,
          sample: sampleFor(keeper, goal),
          cableIds: new Set(patch.cables.map(cable => cable.id)),
        }, signal)
        if (!wanted()) return
        if (res.ok) setAnswer(res.value)
        else report(res.error.kind === 'conflict_cas'
          ? '저장된 패치가 바뀌었습니다. 조합을 닫고 최신 패치를 다시 확인하세요.'
          : res.error.message)
      } catch {
        if (wanted()) report('서버에서 이 사건을 시험하지 못했습니다.')
      }
    })
  }
  return html`
    <div className="pb-recipe-controls">
      ${fixedWorker ? html`<p>작업한 Keeper · ${fixedWorker}</p>` : (requiredActor || context === 'task') && html`
        <${Endpoint} label=${keeperLabel} id=${workspaceVerdict ? 'recipe-trial-producer' : 'recipe-trial-actor'} choices=${people}
          value=${keeper} empty=${requiredActor ? undefined : workspaceVerdict ? '작업자 지정 안 함' : '작성자 지정 안 함'}
          onPick=${(value: string) => { clear(); setKeeper(value) }} />
      `}
      ${(canScope || context === 'goal') && html`
        <${Endpoint} label=${canScope ? '사건에 연결한 목표' : '사건이 생긴 목표'} id="recipe-trial-goal"
          choices=${[...ports.goals].map(value => ({ value, label: value }))} value=${goal}
          empty=${canScope ? '목표 연결 없음' : undefined} onPick=${(value: string) => { clear(); setGoal(value) }} />
      `}
    </div>
    ${note && html`<p>${note}</p>`}
    ${requiredActor && (!choices.length || (fixedWorker && missing)) && html`<p className="pb-recipe-warn">선택할 수 있는 Keeper가 없습니다.</p>`}
    ${!turn && (context === 'member' || (owner?.kind === 'keeper' && context === 'fixed')) && html`
      <p>승인 예시는 작업에 연결되지 않은 가상 도구 요청입니다.</p>
    `}
    <button type="button" className="pb-btn" data-testid="recipe-trial-run" onClick=${test} disabled=${loading || !complete}>
      ${loading ? '시험 중…' : canScope && goal ? '목표 연결 유무 비교' : '이 사건 시험'}
    </button>
    ${error && html`<p role="alert" className="pb-recipe-warn">${error}</p>`}
    <div aria-live="polite" aria-busy=${loading}>
      ${answer && complete && html`<${TrialReport} answer=${answer} ports=${ports} composition=${composition}
        revise=${(field: RecipientField) => revise(field, { account: trial.account, from, scope, keeper, goal })} />`}
    </div>
    <p>이 초안만 켰다고 가정합니다. 지금의 그룹과 권한으로 전달 이력이 없는 새 사건을 판정합니다. 패치 저장, 실제 전달과 모델·도구 실행은 없습니다.</p>
  `
}

export function Trial(props: TrialProps) {
  const { trial, ports, routes, composition, scope } = props
  const sources = [...new Set(routes.map(row => row.source))]
  const retry = trial.kind === 'server' && props.retry?.account === trial.account ? props.retry : null
  const [from, choose] = useState(retry && sources.includes(retry.from) ? retry.from : sources[0]!)
  const header = useRef<HTMLHeadingElement>(null)
  useLayoutEffect(() => { header.current?.focus() }, [])
  const context = contextOf(from)
  const revision = trial.kind === 'server' && props.append ? trial.revision : null
  // A lamp changes every time a Keeper starts or ends a turn. A result
  // records a point in time. Only changes to identities invalidate it.
  const roster = ports.groups.map(g => [g.id, g.members.map(m => m.name).sort()] as const)
    .sort(([a], [b]) => a.localeCompare(b))
  return html`
    <div className="pb-recipe-scroll">
      <div className="pb-recipe-column pb-recipe-trial">
        <h4 tabIndex=${-1} ref=${header}>${trial.kind === 'server' ? '저장 전 서버에서 경로 시험' : '오프라인 조건 실습'}</h4>
        <div className="pb-recipe-controls">
          <label>시험할 사건
            <select value=${from} data-testid="recipe-trial-from"
              onChange=${(e: ChangeEvent<HTMLSelectElement>) => choose(e.currentTarget.value)}>
              ${sources.map(source => html`<option key=${source} value=${source}>${shortJackLabel(source, ports.names)}</option>`)}
            </select>
          </label>
        </div>
        ${trial.kind === 'example'
          ? html`<${ExampleEvent} key=${from} from=${from} ports=${ports} composition=${composition} scope=${scope} />`
          : context ? html`
            <${ServerEvent} key=${JSON.stringify([trial.account, revision, composition.patch.toml, from,
              [...ports.keepers].sort(), roster, [...ports.goals].sort()])}
              trial=${trial} from=${from} composition=${composition} scope=${scope} ports=${ports} context=${context}
              revision=${revision} retry=${retry?.from === from ? retry : null} revise=${props.revise} />
          ` : html`<p className="pb-recipe-warn">이 출력만으로는 검사를 시작한 그룹을 알 수 없습니다. 검사 그룹의 출력을 고르세요.</p>`}
      </div>
    </div>
  `
}
