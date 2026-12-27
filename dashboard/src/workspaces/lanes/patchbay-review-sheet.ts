import { useMemo, useRef, useState, type ChangeEvent, type SyntheticEvent } from 'react'
import { isEpochCurrent } from '../../core/auth'
import { html } from '../../lib/html'
import { useEpochAdvance } from '../../lib/use-epoch-advance'
import { useFocusScope } from '../../lib/use-focus-scope'
import { useDialogWhileMounted } from './patchbay-dialog'
import { renderPatchToml, type PatchbayPatch } from '../../patchbay/patchbay-model'
import { ConnectionChanges } from './patchbay-plan-diff'
import { asCurrentDraft, connectionEdits, versionsFor, type Version } from './patchbay-revisions'

interface Props {
  readonly draft: PatchbayPatch
  readonly stored: PatchbayPatch | null
  readonly groups: ReadonlyMap<string, string>
  readonly epoch: number
  readonly isNew: boolean
  readonly dirty: boolean
  readonly disabled: boolean
  readonly apply: (patch: PatchbayPatch) => void
}
interface Compared {
  readonly version: Version
  readonly current: string
  readonly revision: string | null
}

export function ReviewVersions(props: Props) {
  const [opened, setOpened] = useState<Compared | null>(null)
  const trigger = useRef<HTMLButtonElement>(null)
  const { draft, stored, dirty, isNew } = props
  const choices = useMemo(() => versionsFor(draft, stored, dirty, isNew), [draft, stored, dirty, isNew])
  // A route transition may keep the old rack mounted until the next read.
  // Drop the open comparison, including the prior TOML, on the credential change.
  useEpochAdvance(props.epoch, () => setOpened(null))
  if (!isEpochCurrent(props.epoch)) return null
  const first = choices[0]
  const choose = (version: Version) => setOpened({
    version, current: renderPatchToml(draft), revision: stored?.revision ?? null,
  })
  return html`
    ${first && html`
      <button className="pb-btn" ref=${trigger} type="button" disabled=${props.disabled}
        aria-haspopup="dialog" onClick=${() => choose(first)}>
        ${dirty ? '변경 검토' : '이전 버전'}
      </button>
    `}
    ${opened && html`<${ReviewSheet} ...${props} choices=${choices} opened=${opened} choose=${choose}
      close=${() => setOpened(null)} focusAfter=${() => trigger.current} />`}
  `
}

function ReviewSheet(props: Props & {
  readonly choices: readonly Version[]
  readonly opened: Compared
  readonly choose: (version: Version) => void
  readonly close: () => void
  readonly focusAfter: () => HTMLElement | null
}) {
  const { draft, stored, opened, choices, close } = props
  const dialog = useDialogWhileMounted(props.focusAfter)
  const panel = useRef<HTMLDivElement>(null)
  useFocusScope({ containerRef: panel, active: true, initialFocus: 'container', restoreFocus: false })
  const version = choices.find((choice) => choice.kind === opened.version.kind)
  const before = opened.version.document
  const changed = !version || opened.revision !== (stored?.revision ?? null)
    || opened.current !== renderPatchToml(draft) || renderPatchToml(version.document) !== renderPatchToml(before)
  const edits = connectionEdits(before, draft)
  const restore = () => {
    if (changed || props.disabled || !isEpochCurrent(props.epoch) || !version) return
    props.apply(asCurrentDraft(draft, stored, version))
    close()
  }
  const state = (doc: PatchbayPatch) => doc.enabled ? '켜짐' : '꺼짐'
  const title = (doc: PatchbayPatch) => doc.name || doc.id
  const summary = (doc: PatchbayPatch) => [
    title(doc), state(doc), `연결 ${doc.cables.length}개`, `승인 규칙 ${doc.outsideText?.length ?? 0}개`,
    `심판 ${doc.judges?.length ?? 0}명`,
  ].join(' · ')
  const nonWiring = (doc: PatchbayPatch) => renderPatchToml({ ...doc, cables: [] })
  // An edited draft keeps the revision for its next conditional save.
  // Only the actual stored document has that revision as its identity.
  const comparingSaved = opened.version.kind === 'base' || opened.version.kind === 'previous'
  return html`
    <dialog ref=${dialog} className="pb-sheet-backdrop" aria-label="패치 버전 비교"
      onCancel=${(event: SyntheticEvent) => { event.preventDefault(); close() }}>
      <div ref=${panel} tabIndex=${-1} className="pb-role-sheet pb-plan-sheet">
        <header>
          <h2 className="pb-sheet-title">패치 버전 비교</h2>
          <button type="button" className="pb-btn" onClick=${close}>닫기</button>
        </header>
        ${changed ? html`<p role="alert">버전이 바뀌었습니다. 닫고 다시 비교해 주세요.</p>` : html`
          <label>비교 기준
            <select value=${opened.version.kind} onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
              const option = choices.find((choice) => choice.kind === e.currentTarget.value)
              if (option) props.choose(option)
            }}>
              ${choices.map((option) => html`<option key=${option.kind} value=${option.kind}>${option.name}</option>`)}
            </select>
          </label>
          <p><strong>${opened.version.name}</strong> · ${summary(before)}</p>
          <p><strong>${props.dirty ? '현재 초안' : '현재 저장본'}</strong> · ${summary(draft)}</p>
          ${(edits.added.length > 0 || edits.removed.length > 0) && html`
            <h3 className="pb-sheet-title">기준에서 현재까지 바뀐 연결</h3>
            <${ConnectionChanges} before=${before} patch=${draft} groups=${props.groups} ...${edits} />
          `}
          ${nonWiring(before) !== nonWiring(draft) && html`<p role="status">연결 외 설정도 바뀌었습니다. 두 문서를 비교하세요.</p>`}
          ${[
            { name: '기준', doc: before, revision: comparingSaved ? before.revision : null },
            { name: '현재', doc: draft, revision: props.dirty ? null : stored?.revision },
          ].map(({ name, doc, revision }) => html`
            <details key=${name}><summary>${name} 문서 보기</summary>
              ${revision && html`<p className="pb-plan-note">저장 버전 <code>${revision}</code></p>`}
              <pre className="pb-plan-answer">${renderPatchToml(doc)}</pre>
            </details>
          `)}
          <p className="pb-plan-note">비교 기준의 내용으로 현재 초안을 바꿉니다. 저장하면 패치는
            ${before.enabled ? '켜집니다.' : '꺼집니다.'} 실제로 전달된 신호나 그룹 배정은 그대로입니다.
            이 탭의 비교 기록은 새로고침하거나 로그아웃하면 사라집니다.</p>
          <footer>
            <button type="button" className="pb-btn" onClick=${close}>현재 내용 유지</button>
            <button type="button" className="pb-btn pb-btn--primary" disabled=${props.disabled} onClick=${restore}>기준을 초안으로 복원</button>
          </footer>
        `}
      </div>
    </dialog>
  `
}
