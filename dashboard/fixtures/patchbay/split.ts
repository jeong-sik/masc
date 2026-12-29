import { useState, type ChangeEvent } from 'react'
import { html } from '../../src/lib/html'
import { approvalRuleLabel as label } from '../../src/lib/patchbay-approval-labels'
import { inJack, outJack } from '../../src/lib/patchbay-address'
import { parseEffectFilter } from '../../src/patchbay/patchbay-effect-filter'
import { newCable, type PatchbayCable } from '../../src/patchbay/patchbay-model'
import { splitToolScope, toolBranch } from '../../src/patchbay/patchbay-tool-branch'
import { ToolSplitPreview } from '../../src/workspaces/lanes/patchbay-tool-split'

const effects = ['answers_here', 'posts_elsewhere', 'runs_code']
const judges = ['code-check', 'channel-check']
const from = outJack('keeper:dawn', 'tool_input')
const to = inJack('keeper:dawn', 'tool_run')
const original = { ...newCable([], from, to), judge: 'team-check' }
const saved = [original]

/** Exercise the filters on the actual draft cables, independently of the pickers. */
function targetOf(cables: readonly PatchbayCable[], effect: string) {
  const matches = cables.filter(cable => {
    const filter = parseEffectFilter(cable.whenFilter)
    return filter.kind === 'every' || (filter.kind === 'these' && filter.effects.includes(effect))
  })
  return matches.length === 1 ? matches[0]?.judge : null
}

export function SplitExample() {
  const [effect, choose] = useState('runs_code')
  const [judge, assign] = useState('code-check')
  const [draft, stage] = useState<readonly PatchbayCable[]>(saved)
  const [trial, tryCall] = useState('runs_code')
  const split = splitToolScope(original, effect, effects)
  if (!split) return html`<p role="alert">나눌 케이블을 찾지 못했습니다.</p>`
  const ready = draft !== saved
  const target = targetOf(draft, trial)
  const apply = () => {
    stage(toolBranch(newCable(saved, from, to), { route: split, judge }).append(saved))
    tryCall(effect)
  }
  return html`
    <div className="split split-example">
      <section className="panel">
        <h2>dawn · ${ready ? '분리한 초안' : '분리 미리보기'}</h2>
        <div className="row">
          <label>분리할 작업
            <select disabled=${ready} value=${effect} onChange=${(e: ChangeEvent<HTMLSelectElement>) => choose(e.currentTarget.value)}>
              ${effects.map(item => html`<option key=${item} value=${item}>${label(item)}</option>`)}
            </select>
          </label>
          <label>새 케이블의 심판
            <select disabled=${ready} value=${judge} onChange=${(e: ChangeEvent<HTMLSelectElement>) => assign(e.currentTarget.value)}>
              ${judges.map(item => html`<option key=${item} value=${item}>${item}</option>`)}
            </select>
          </label>
        </div>
        <${ToolSplitPreview} split=${split} target=${judge} testedJudge=${ready ? target : null} />
        <button type="button" className="run" onClick=${ready ? () => stage(saved) : apply}>
          ${ready ? '분리 되돌리기' : '초안에서 분리'}
        </button>
      </section>
      <aside className="panel">
        <h2>어느 심판에게 갈까요?</h2>
        <p>작업을 눌러 ${ready ? '분리한 초안' : '분리 전 연결'}을 시험하세요. 실제 호출은 없습니다.</p>
        ${effects.map(item => html`<button type="button" key=${item} aria-pressed=${trial === item}
          onClick=${() => tryCall(item)}>${label(item)}</button>`)}
        <p role="status" data-outcome=${target === original.judge ? 'original' : target ? 'moved' : 'unknown'}>
          ${label(trial)} → <strong>${target ?? '연결 확인 필요'}</strong>
        </p>
      </aside>
    </div>
  `
}
