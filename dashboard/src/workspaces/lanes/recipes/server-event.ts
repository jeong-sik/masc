import { useState, type ReactNode } from 'react'
import type { PlanExample, Rehearse, Rehearsal } from '../../../api/patchbay-plan-wire'
import { html } from '../../../lib/html'
import { useLatestRead } from '../../../lib/use-request'
import type { PatchbayPatch } from '../../../patchbay/patchbay-model'
import { trialInput } from '../patchbay-trial-input'
import type { Ports } from './ports'
import { Endpoint } from './endpoint'

export interface ServerTrial {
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
  readonly tool: string
}

/** Discard both decisions on a change to the people, inputs or versions. */
export function trialRoster(ports: Ports, context: PlanExample['context'] | undefined) {
  return [
    context, context === 'approval' || context === 'member_approval' ? [...ports.tools].sort() : null,
    [...ports.keepers].sort(), [...ports.goals].sort(),
    ports.groups.map(g => [g.id, g.members.map(m => m.name).sort()] as const)
      .sort(([a], [b]) => a.localeCompare(b)),
  ]
}

export function ServerEvent({ trial, from, scope, ports, patch, before, revision, context, retry, result }: {
  readonly trial: ServerTrial
  readonly from: string
  readonly scope: string
  readonly ports: Ports
  readonly patch: PatchbayPatch
  readonly before?: PatchbayPatch
  readonly retry?: TrialInputs | null
  readonly result: (answer: Rehearsal, inputs: TrialInputs) => ReactNode
  readonly context: PlanExample['context']
  readonly revision: string | null
}) {
  const { drop, loading, run } = useLatestRead()
  const { workspaceVerdict, approval, requiredActor, chooseActor, fixedWorker, choices, keeperLabel, canScope, note, sampleFor } =
    trialInput(from, context, ports)
  const [tool, setTool] = useState(approval ? retry?.tool ?? '' : '')
  const [keeper, setKeeper] = useState(fixedWorker ?? retry?.keeper ?? '')
  const [goal, setGoal] = useState(retry && retry.scope === scope ? retry.goal : canScope ? scope : '')
  const [answer, setAnswer] = useState<Rehearsal | null>(null)
  const [error, report] = useState<{ message: string; detail?: string } | null>(null)
  const missing = keeper ? !choices.includes(keeper) : requiredActor
  const complete = !missing && (!tool || ports.tools.includes(tool)) && (goal ? ports.goals.has(goal) : context !== 'goal')
  const people = choices.map(value => ({ value, label: value }))
  const clear = () => { drop(); setAnswer(null); report(null) }
  const test = () => {
    if (loading || !complete) return
    clear()
    void run(async (signal, wanted) => {
      try {
        const res = await trial.rehearse(trial.account, {
          patchId: patch.id, expectedRevision: revision, draftToml: patch.toml, context,
          sample: sampleFor(keeper, goal, tool),
          cableIds: new Set(patch.cables.map(cable => cable.id)),
          ...(before && { beforeCableIds: new Set(before.cables.map(cable => cable.id)) }),
        }, signal)
        if (!wanted()) return
        if (res.ok) {
          if (res.value.kind === 'blocked') report({ message: `켤 수 없는 구성이라 시험하지 않았습니다. ${res.value.reason}` })
          else setAnswer(res.value)
        } else if (res.error.kind === 'conflict_cas') {
          report({ message: '저장된 패치가 바뀌었습니다. 창을 닫고 최신 패치를 다시 확인하세요.' })
        } else if (before && res.error.status === 400) {
          report({
            message: '서버가 전후 시험을 거절했습니다. 사건과 연결을 확인하세요. 이전 버전의 서버에서는 전후 시험을 지원하지 않습니다.',
            detail: res.error.message,
          })
        } else report({ message: res.error.message })
      } catch {
        if (wanted()) report({ message: '서버에서 이 사건을 시험하지 못했습니다.' })
      }
    })
  }
  return html`
    <div className="pb-recipe-controls">
      ${fixedWorker ? html`<p>작업한 Keeper · ${fixedWorker}</p>` : chooseActor && html`
        <${Endpoint} label=${keeperLabel} id=${workspaceVerdict ? 'recipe-trial-producer' : 'recipe-trial-actor'} choices=${people}
          value=${keeper} empty=${requiredActor ? undefined : workspaceVerdict ? '작업자 지정 안 함' : '작성자 지정 안 함'}
          onPick=${(value: string) => { clear(); setKeeper(value) }} />
      `}
      ${approval && html`
        <${Endpoint} label="승인 요청 도구" id="recipe-trial-tool" choices=${ports.tools.map(value => ({ value, label: value }))}
          value=${tool} empty="가상 도구" onPick=${(value: string) => { clear(); setTool(value) }} />
      `}
      ${(canScope || context === 'goal') && html`
        <${Endpoint} label=${canScope ? '사건에 연결한 목표' : '사건이 생긴 목표'} id="recipe-trial-goal"
          choices=${[...ports.goals].map(value => ({ value, label: value }))} value=${goal}
          empty=${approval ? '작업 연결 없음' : canScope ? '목표 연결 없음' : undefined} onPick=${(value: string) => { clear(); setGoal(value) }} />
      `}
    </div>
    ${note && html`<p>${note}</p>`}
    ${requiredActor && (!choices.length || (fixedWorker && missing)) && html`<p className="pb-recipe-warn">선택할 수 있는 Keeper가 없습니다.</p>`}
    ${approval && !before && goal && html`<p>같은 작업과 도구로 목표 연결만 바꿔 비교합니다.</p>`}
    <button type="button" className="pb-btn" data-testid="recipe-trial-run" onClick=${test}
      disabled=${!complete} aria-disabled=${loading || !complete} aria-busy=${loading}>
      ${loading ? '시험 중…' : before ? '같은 사건으로 비교' : canScope && goal ? '목표 연결 유무 비교' : '이 사건 시험'}
    </button>
    ${error && html`<div role="alert" className="pb-recipe-warn">
      ${error.message}
      ${error.detail && html`<details><summary>서버 응답 보기</summary>${error.detail}</details>`}
    </div>`}
    <div aria-live="polite" aria-busy=${loading}>
      ${answer && complete && result(answer, { account: trial.account, from, scope, keeper, goal, tool })}
    </div>
    <p>${before ? '두 버전을 각각 켰다고 가정합니다.' : '이 초안만 켰다고 가정합니다.'} 지금의 그룹과 권한으로 전달 이력이 없는 새 사건을 판정합니다. 패치 저장, 실제 전달과 모델·도구 실행은 없습니다.</p>
  `
}
