import { html } from '../../lib/html'
import { approvalRuleLabel } from '../../lib/patchbay-approval-labels'
import { humanGateLabel } from '../../patchbay/patchbay-model'
import type { ToolSplit } from '../../patchbay/patchbay-tool-branch'
import { ShellIcon } from '../../shell/icons'
import './patchbay-tool-split.css'

export function ToolSplitPreview({ split, target, testedJudge }: {
  readonly split: ToolSplit
  readonly target: string
  readonly testedJudge?: string | null
}) {
  const { source, effect, judge, remaining, expandsAny } = split
  return html`
    <div className="pb-split-preview" role="group" aria-label=${testedJudge ? '분리한 초안' : '분리 미리보기'}>
      <div className="pb-split-map">
        <div className="pb-split-source">
          <span>분리 전 · ${source.id}</span>
          <strong>${judge}</strong>
        </div>
        <div className="pb-split-paths">
          <div className="pb-split-path" data-branch="move" data-tested=${testedJudge === target}>
            <div><span>새 케이블</span><strong>${approvalRuleLabel(effect)}</strong></div>
            <span className="pb-split-link" aria-hidden="true"></span>
            <strong><${ShellIcon} name="models" size=${14} />${target || '심판 선택'}</strong>
          </div>
          <div className="pb-split-path" data-branch="keep" data-tested=${testedJudge === judge}>
            <div><span>기존 케이블에 유지</span><strong>${remaining.map(approvalRuleLabel).join(' · ')}</strong></div>
            <span className="pb-split-link" aria-hidden="true"></span>
            <strong><${ShellIcon} name="models" size=${14} />${judge}</strong>
          </div>
        </div>
      </div>
      ${source.gate && html`<p>두 선의 통과 조건 · ${humanGateLabel(source.gate)}</p>`}
      ${expandsAny && html`<p>‘모든 호출’을 위 작업들로 나눕니다. 나중에 서버에 추가되는 작업은 이 두 심판을 거치지 않고 기존 Gate 설정을 따릅니다.</p>`}
    </div>
  `
}
