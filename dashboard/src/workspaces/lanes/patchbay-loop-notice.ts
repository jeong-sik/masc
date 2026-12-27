/**
 * The notice a patch shows when its cables keep one another going with no Keeper choosing a step.
 *
 * The server finds the loop with the groups' members as they are now (`PatchbayPatch.selfRunningLoop`), and it
 * refuses to save a patch that is on one. A Keeper joining a group can close a loop in a patch nobody saved
 * again; when a turn ends, the server then holds back the delivery that leads back to that turn, and the passage
 * record says so. This screen holds no copy of the rule: it prints the steps the server names.
 */

import { html } from '../../lib/html'
import { wakeModeText } from './patchbay-keeper-card'
import { describeCableFlow, type PatchbayLoopStep, type PatchbayPatch } from '../../patchbay/patchbay-model'
import { undeliveredText } from '../../lib/patchbay-delivery'

/** The loop the server named for the patch. Null when it named none, or has not answered for this document. */
export function loopOf(patch: PatchbayPatch | null): readonly PatchbayLoopStep[] | null {
  const steps = patch?.selfRunningLoop ?? null
  return steps === null || steps.length === 0 ? null : steps
}

/** A step in words: the cable as the rack names it, and the Keeper whose turn its delivery opens. */
export function loopStepText(
  step: PatchbayLoopStep,
  patch: PatchbayPatch,
  groupNameById: ReadonlyMap<string, string>,
): string {
  const cable = step.patchId === patch.id ? patch.cables.find((one) => one.id === step.cableId) : undefined
  const flow = cable !== undefined
    ? describeCableFlow(cable, groupNameById, new Map(patch.utilities.map((util) => [util.id, util])))
    : `패치 ${step.patchId}의 케이블 ${step.cableId}`
  return step.keeperName === null ? flow : `${flow} (${step.keeperName}의 턴을 엽니다)`
}

/** Whether the loop passes a Keeper's turn. One that does not is made of Add-on actions, new readings and deliberations only. */
function opensATurn(steps: readonly PatchbayLoopStep[]): boolean {
  return steps.some((step) => step.keeperName !== null)
}

const UNPLUG_BREAKS_LOOP = '케이블 하나를 빼면 고리가 끊깁니다.'

/** How the reader breaks the loop. Only a delivery that opens a Keeper's turn can wait for the next turn. */
export function loopWayOutText(steps: readonly PatchbayLoopStep[]): string {
  return opensATurn(steps)
    ? `${UNPLUG_BREAKS_LOOP} Keeper로 가는 케이블 하나를 「${wakeModeText('CARRY')}」으로 바꾸면 저장할 수 있습니다. 그때 고리는 그 Keeper의 주기 점검마다 턴 하나씩 이어집니다.`
    : UNPLUG_BREAKS_LOOP
}

export function LoopNotice(props: {
  readonly patch: PatchbayPatch
  readonly steps: readonly PatchbayLoopStep[]
  readonly groupNameById: ReadonlyMap<string, string>
}) {
  return html`
    <div className="pb-alert pb-loop-notice" role="alert" data-testid="patchbay-loop-notice">
      <div>
        <p>
          지금 구성원으로는 이 패치가 저절로 돕니다. 아무도 고르지 않아도 아래 전달이 차례로 이어지고, 마지막
          전달이 첫 전달을 다시 부릅니다.
        </p>
        <ol>
          ${props.steps.map((step) => html`
            <li key=${`${step.patchId}/${step.cableId}/${step.keeperName ?? ''}`}>
              ${loopStepText(step, props.patch, props.groupNameById)}
            </li>
          `)}
        </ol>
        <p>이대로는 저장되지 않습니다. ${loopWayOutText(props.steps)}</p>
        ${opensATurn(props.steps) && html`
          <p>
            이미 저장된 패치라면 서버는 끝난 턴으로 되돌아오는 전달을 하지 않고, 통과 기록에
            「${undeliveredText('self_running_loop')}」 줄을 남깁니다.
          </p>
        `}
      </div>
    </div>
  `
}
