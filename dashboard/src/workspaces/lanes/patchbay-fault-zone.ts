/** What the server could not read or use of the workspace's patchbay files, listed on the top shelf. */

import { html } from '../../lib/html'
import { approvalProblems } from './patchbay-approval-rules'
import { PASSAGE_RECORD_FAILED, PASSAGE_RECORD_WORD, unreadableLinesText } from '../../components/patchbay/patchbay-cable-passages'
import type { PatchbayRefusedFile, PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { refusedReasonLabel } from '../../lib/patchbay-refused-reason'
import { shutGuestPathWords } from './patchbay-shut-guest-path'

/** The reason in words, and under it the server's own sentence on what it found: the code is the title. */
function refusedFile(kind: 'patch' | 'template' | 'group', f: PatchbayRefusedFile) {
  return html`
    <div key=${`${kind}-${f.idOrFile}`} data-testid=${`pb-fault-${kind}-${f.idOrFile}`} title=${f.reason}>
      ${kind === 'template' ? '템플릿 ' : ''}${f.idOrFile} · ${refusedReasonLabel(f.reason)}
      ${f.detail !== null && html`<span className="pb-fault-detail">${f.detail}</span>`}
    </div>
  `
}

export function FaultZone({ snapshot }: { readonly snapshot: PatchbaySnapshot | null }) {
  const ruleProblems = approvalProblems(snapshot?.outsideTextPolicy)
  const unreadableLines = snapshot?.passageUnreadableLines ?? 0
  const count = ruleProblems.length
    + (snapshot?.passageReadError ? 1 : 0)
    + (unreadableLines > 0 ? 1 : 0)
    + (snapshot?.refusedGroups.length ?? 0)
    + (snapshot?.refusedPatches.length ?? 0)
    + (snapshot?.shutGuestPaths.length ?? 0)
    + (snapshot?.refusedTemplates.length ?? 0)
    + (snapshot?.unresolvedKeepers.length ?? 0)
  if (count === 0) return null
  return html`
    <div className="pb-zone pb-zone--top pb-zone--fault" data-testid="pb-zone-faults">
      <div className="pb-zone-head">
        <span>설정 점검</span>
      </div>
      <div className="pb-zone-cards">
        <article className="pb-strip-card pb-strip-card--top pb-strip-card--fault" data-testid="pb-mod-faults">
          <div className="pb-strip-body" data-pb-zone="top-control">
            <span className="pb-kicker">설정 오류</span>
            <h2 className="pb-strip-title">${count}건 확인 필요</h2>
            <div className="pb-fault-list mono">
              ${ruleProblems.map((problem) => html`
                <div key=${problem} role="alert" data-testid="pb-fault-approval">
                  도구 실행 승인<span className="pb-fault-detail">${problem}</span>
                </div>
              `)}
              ${snapshot?.passageReadError && html`<div title=${snapshot.passageReadError}>${PASSAGE_RECORD_FAILED} · ${snapshot.passageReadError}</div>`}
              ${unreadableLines > 0 && html`
                <div data-testid="pb-fault-passage-lines">
                  ${PASSAGE_RECORD_WORD}<span className="pb-fault-detail">${unreadableLinesText(unreadableLines)}</span>
                </div>
              `}
              ${snapshot?.refusedPatches.map((f) => refusedFile('patch', f))}
              ${snapshot?.refusedTemplates.map((f) => refusedFile('template', f))}
              ${snapshot?.refusedGroups.map((f) => refusedFile('group', f))}
              ${snapshot?.shutGuestPaths.map((path) => {
                const { state, remedy } = shutGuestPathWords(path)
                return html`
                  <div key=${`gp-${path.keeperName}`} data-testid=${`pb-fault-guest-path-${path.keeperName}`}>
                    ${path.keeperName} · ${state}
                    <span className="pb-fault-detail">${remedy}</span>
                  </div>
                `
              })}
              ${snapshot?.unresolvedKeepers.map((u) => html`
                <div key=${`uk-${u.keeperName}`} title=${u.detail ?? u.groupRef}>${u.keeperName} · ${u.status}</div>
              `)}
            </div>
          </div>
        </article>
      </div>
    </div>
  `
}
