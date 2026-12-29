import type { PlanSample } from '../../api/patchbay-plan-wire'
import { parseOutJack } from '../../patchbay/patchbay-model'

/** The planner and recipe rack submit the same event. On a workspace
 * verdict the optional Keeper supplied the work. On a personal or group
 * output the required worker is already bound by the server's work example. */
export function trialInput(from: string) {
  const jack = parseOutJack(from)
  const owner = jack?.owner
  const kind = jack?.port.kind
  const workspaceVerdict = owner?.kind === 'domain' && owner.source === 'verifier'
  const verdict = kind === 'verdict_approved' || kind === 'verdict_rejected' || kind === 'verdict_stopped'
  const assumesOwner = kind === 'task_claimed' || kind === 'task_started' || kind === 'task_submitted' || kind === 'task_done'
  const note = verdict
    ? '판정은 운영자나 시스템이 내립니다. 작업한 Keeper는 담당자 우선 배정에 쓰이며 판정 작성자로 제외되지 않습니다.'
      + (workspaceVerdict ? ' 지정하면 개인과 소속 그룹의 판정 출력도 함께 시험합니다.' : '')
    : assumesOwner ? '선택한 Keeper를 작업 담당자로 가정합니다.' : null
  const sampleFor = (keeper: string, goal: string): PlanSample => ({
    from,
    actor: workspaceVerdict ? null : keeper || null,
    ...(workspaceVerdict && keeper && { producer: keeper }),
    goalId: goal || null,
  })
  return { owner, kind, workspaceVerdict, note, sampleFor }
}
