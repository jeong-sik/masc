import { acceptsLinkedGoal, type PlanExample, type PlanSample } from '../../api/patchbay-plan-wire'
import { parseOutJack } from '../../patchbay/patchbay-model'
import type { Ports } from './recipes/ports'

export type TrialCatalog = Pick<Ports, 'keepers' | 'groups' | 'tools'>

/** The planner and recipe rack submit the same event. On a workspace
 * verdict the optional Keeper supplied the work. On a personal or group
 * output the required worker is already bound by the server's work example. */
export function trialInput(from: string, context: PlanExample['context'] | undefined, catalog: TrialCatalog) {
  const jack = parseOutJack(from)
  const owner = jack?.owner
  const kind = jack?.port.kind
  const workspaceVerdict = context === 'verdict'
  const approval = context === 'approval' || context === 'member_approval'
  const requiredActor = context === 'check' || context === 'member' || context === 'member_approval' || context === 'work'
  const chooseActor = requiredActor || context === 'task' || workspaceVerdict
  const fixedWorker = context === 'work' && owner?.kind === 'keeper' ? owner.name : null
  const members = (context === 'member' || context === 'member_approval' || context === 'work') && owner?.kind === 'group'
    ? catalog.groups.find(g => g.id === owner.id)?.members ?? [] : null
  const choices = catalog.keepers.filter(name => !members || members.some(m => m.name === name))
  const keeperLabel = workspaceVerdict || context === 'work' ? '작업한 Keeper'
    : context === 'member' ? '턴을 마친 그룹 멤버'
    : context === 'member_approval' ? '승인을 요청한 그룹 멤버'
    : context === 'check' ? '검사를 시작한 Keeper' : '사건 작성자'
  const canScope = acceptsLinkedGoal(context)
  const verdict = kind === 'verdict_approved' || kind === 'verdict_rejected' || kind === 'verdict_stopped'
  const assumesOwner = kind === 'task_claimed' || kind === 'task_started' || kind === 'task_submitted' || kind === 'task_done'
  const note = approval
    ? '실제 도구를 호출하지 않습니다. 목표를 고르면 그 목표에 연결한 가상 작업에서 승인을 요청합니다.'
    : verdict
    ? '판정은 운영자나 시스템이 내립니다. 작업한 Keeper는 담당자 우선 배정에 쓰이며 판정 작성자로 제외되지 않습니다.'
      + (workspaceVerdict ? ' 지정하면 개인과 소속 그룹의 판정 출력도 함께 시험합니다.' : '')
    : assumesOwner ? '선택한 Keeper를 작업 담당자로 가정합니다.' : null
  const sampleFor = (keeper: string, goal: string, tool = ''): PlanSample => ({
    from,
    actor: !workspaceVerdict && chooseActor && keeper ? keeper : null,
    ...(approval && tool && { toolName: tool }),
    ...(workspaceVerdict && keeper && { producer: keeper }),
    goalId: goal || null,
  })
  return { workspaceVerdict, approval, requiredActor, chooseActor, fixedWorker, choices, keeperLabel, canScope, note, sampleFor }
}
