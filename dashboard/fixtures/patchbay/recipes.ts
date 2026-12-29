import { useState } from 'react'
import { html } from '../../src/lib/html'
import { outJack } from '../../src/lib/patchbay-address'
import { describeCableFlow, type PatchbayGroup, type PatchbayPatch } from '../../src/patchbay/patchbay-model'
import { RecipeBrowser } from '../../src/workspaces/lanes/recipes/browser'
import { CopyText } from '../../src/workspaces/lanes/recipes/guide'
import type { Inventory } from '../../src/workspaces/lanes/recipes/ports'

const groups: PatchbayGroup[] = [
  { id: 'legal', name: '법무' }, { id: 'finance', name: '재무' },
  { id: 'qa', name: '품질 검수' }, { id: 'ops', name: '운영' },
].map(({ id, name }) => ({
  id, name, instructions: '', description: '', goals: [], requiredIdentities: [],
  members: [{ name: `${id}-desk`, status: 'IDLE' }, { name: `${id}-lead`, status: 'BUSY' }],
  checks: id === 'qa' ? [{ name: 'quality', runner: null, harnessSha256: null,
    timeoutSec: null, argv: ['check'], steps: ['evidence'] }] : [],
  outJacks: [], checkRuns: null,
}))
const names = new Map(groups.map(g => [g.id, g.name]))
const offer = (address: string, ...ports: string[]) => ports.map(port => ({ jack: outJack(address, port), produced: true }))
const inventory: Inventory = {
  groups, templates: [],
  configuredKeeperNames: ['coordinator', 'auditor', ...groups.flatMap(g => g.members.map(m => m.name))],
  outJacks: [
    ...offer('board:requests', 'post_published', 'comment_published', 'upvoted'),
    ...offer('domain:tasks', 'task_created', 'task_claimed', 'task_started', 'task_submitted', 'task_done', 'task_cancelled'),
    ...offer('domain:verifier', 'all', 'verdict_approved', 'verdict_rejected', 'verdict_stopped'),
    ...offer('goal:rollout', 'criterion_reviewed', 'executing', 'verifying', 'paused', 'dropped', 'awaiting_confirmation', 'blocked', 'completed'),
    ...offer('keeper:coordinator', 'turn_closed'),
    ...offer('group:qa', 'check_passed', 'check_failed', 'check_stopped', 'check_invalid'),
    ...offer('group:ops', 'approval_requested', 'approval_approved', 'approval_rejected', 'all_idle'),
    ...offer('tool:masc_lane_act', 'succeeded', 'failed'),
    ...offer('addon:contracts/joint-review', 'review_state'),
    ...offer('addon:operations/incoming', 'received', 'action_completed:report'),
  ],
}

export function RecipeExample() {
  const [patch, setPatch] = useState<PatchbayPatch | null>(null)
  const [view, setView] = useState(false)
  const utilities = new Map(patch?.utilities.map(item => [item.id, item]))
  return view && patch ? html`
    <section className="panel">
      <h2>${patch.name} · 꺼진 예시</h2>
      <p>서버에 저장되지 않습니다. 실제 적용할 때는 해당 작업 공간의 출력과 수신자를 다시 고르세요.</p>
      <ul>${patch.cables.map(c => html`<li key=${c.id}>${describeCableFlow(c, names, utilities)}</li>`)}</ul>
      <div className="row">
        <button type="button" onClick=${() => setView(false)}>다른 조합 이어 붙이기</button>
        <${CopyText} label="TOML 복사" text=${patch.toml} />
      </div>
      <pre className="recipe-example-toml">${patch.toml}</pre>
    </section>
  ` : html`
    <div className="recipe-example">
      <${RecipeBrowser} inventory=${inventory} canWrite=${true} isAdmin=${false} base=${patch}
        taken=${patch ? [patch.id] : []} blocked=${null} trial=${{ kind: 'example' }}
        onDraft=${(draft: PatchbayPatch) => { setPatch(draft); setView(true) }} />
    </div>
  `
}
