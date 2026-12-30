import { Suspense, useMemo, useRef, useState, type ChangeEvent, type KeyboardEvent, type SyntheticEvent } from 'react'
import { ErrorBoundary } from '../../components/common/error-boundary'
import { isEpochCurrent } from '../../core/auth'
import { html } from '../../lib/html'
import { isDismissEscape } from '../../lib/keyboard'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { useEpochAdvance } from '../../lib/use-epoch-advance'
import { useFocusScope } from '../../lib/use-focus-scope'
import { useDialogWhileMounted } from './patchbay-dialog'
import { createEmptyPatch, renderPatchToml, type PatchbayPatch } from '../../patchbay/patchbay-model'
import { currentPatchEdit } from './patchbay-edit-rights'
import { comparableReplacement } from './patchbay-revision-conflict'
import { ConnectionChanges } from './patchbay-plan-diff'
import { asCurrentDraft, changedSettings, connectionEdits, versionsFor, type Version } from './patchbay-revisions'
import type { ReviewTrialProps } from './recipes/review-trial'

const preview = createPreloadableLazy(async () => (await import('./recipes/review-trial')).ReviewTrial)

interface Props {
  readonly draft: PatchbayPatch
  readonly stored: PatchbayPatch | null
  readonly groups: ReadonlyMap<string, string>
  readonly epoch: number
  readonly isNew: boolean
  readonly dirty: boolean
  readonly disabled: boolean
  readonly compare?: Pick<ReviewTrialProps, 'trial' | 'snapshot'>
  /** Review what saving would change first, even after accepting a plan. */
  readonly preferSaved?: boolean
  readonly conflict?: boolean
  /** Restoring the current file can remove the button that opened the dialog. */
  readonly focusRack?: () => void
  readonly apply: (patch: PatchbayPatch) => void
}
type Choice = Version & { readonly compareOnly?: boolean }

interface Compared {
  readonly version: Choice
  readonly current: string
  readonly revision: string | null
}

export function ReviewVersions(props: Props) {
  const [opened, setOpened] = useState<Compared | null>(null)
  const trigger = useRef<HTMLButtonElement>(null)
  const { draft, stored, dirty, isNew } = props
  const choices = useMemo<readonly Choice[]>(() => {
    if (props.conflict) {
      const latest = comparableReplacement(draft, stored)
      return latest ? [{ kind: 'base', name: '최신 저장본', document: latest, compareOnly: true }] : []
    }
    const versions = versionsFor(draft, stored, dirty, isNew, props.preferSaved)
    if (!props.preferSaved || !dirty || !currentPatchEdit(draft, isNew, stored)) return versions
    const kind = isNew ? 'empty' : 'base'
    if (versions.some(choice => choice.kind === kind)) return versions
    // A new operator-only patch has no restorable empty version. A change
    // of authority also disallows restoring the base. Compare the current
    // edit only, without granting either document a restore action.
    return [{
      kind, name: isNew ? '새 빈 패치' : '현재 저장본',
      document: stored ?? createEmptyPatch(draft.id), compareOnly: true,
    }, ...versions]
  }, [draft, stored, dirty, isNew, props.preferSaved, props.conflict])
  // A route transition may keep the old rack mounted until the next read.
  // Drop the open comparison, including the prior TOML, on the credential change.
  useEpochAdvance(props.epoch, () => setOpened(null))
  if (!isEpochCurrent(props.epoch)) return null
  const first = choices[0]
  const choose = (version: Choice) => setOpened({
    version, current: renderPatchToml(draft), revision: stored?.revision ?? null,
  })
  const focusAfter = () => {
    if (!trigger.current && isEpochCurrent(props.epoch)) props.focusRack?.()
    return trigger.current
  }
  return html`
    ${first && html`
      <button className="pb-btn" ref=${trigger} type="button" disabled=${props.disabled}
        aria-haspopup="dialog" onClick=${() => choose(first)}>
        ${props.conflict ? '저장본 비교' : dirty ? '변경 검토' : '이전 버전'}
      </button>
    `}
    ${opened && html`<${ReviewSheet} ...${props} choices=${choices} opened=${opened} choose=${choose}
      close=${() => setOpened(null)} focusAfter=${focusAfter} />`}
  `
}

function ReviewSheet(props: Props & {
  readonly choices: readonly Choice[]
  readonly opened: Compared
  readonly choose: (version: Choice) => void
  readonly close: () => void
  readonly focusAfter: () => HTMLElement | null
}) {
  const { draft, stored, opened, choices, close } = props
  const dialog = useDialogWhileMounted(props.focusAfter)
  const panel = useRef<HTMLDivElement>(null)
  const [testing, setTesting] = useState(false)
  useFocusScope({ containerRef: panel, active: true, initialFocus: 'container', restoreFocus: false })
  const version = choices.find((choice) => choice.kind === opened.version.kind)
  const before = opened.version.document
  const changed = !version || version.compareOnly !== opened.version.compareOnly || opened.revision !== (stored?.revision ?? null)
    || opened.current !== renderPatchToml(draft) || renderPatchToml(version.document) !== renderPatchToml(before)
  const edits = connectionEdits(before, draft)
  const restore = () => {
    if (changed || props.disabled || !isEpochCurrent(props.epoch) || !version || version.compareOnly) return
    props.apply(asCurrentDraft(draft, stored, version))
    close()
  }
  const state = (doc: PatchbayPatch) => doc.enabled ? '켜짐' : '꺼짐'
  const title = (doc: PatchbayPatch) => doc.name || doc.id
  const summary = (doc: PatchbayPatch) => [
    title(doc), state(doc), `연결 ${doc.cables.length}개`, `승인 규칙 ${doc.outsideText?.length ?? 0}개`,
    `심판 ${doc.judges?.length ?? 0}명`,
  ].join(' · ')
  const settings = changedSettings(before, draft)
  // An edited draft keeps the revision for its next conditional save.
  // Only the actual stored document has that revision as its identity.
  const comparingSaved = opened.version.kind === 'base' || opened.version.kind === 'previous'
  const resetToSaved = opened.version.kind === 'base'
  return html`
    <dialog ref=${dialog} className="pb-sheet-backdrop" role="dialog" aria-modal="true" aria-label="패치 버전 비교"
      onKeyDown=${(event: KeyboardEvent) => {
        if (!isDismissEscape(event.nativeEvent)) return
        event.stopPropagation()
        event.preventDefault()
        if (!event.repeat) close()
      }}
      onCancel=${(event: SyntheticEvent) => { event.preventDefault(); close() }}>
      <div ref=${panel} tabIndex=${-1} className="pb-role-sheet pb-plan-sheet">
        <header>
          <h2 className="pb-sheet-title">패치 버전 비교</h2>
          <button type="button" className="pb-btn" onClick=${close}>닫기</button>
        </header>
        ${changed ? html`<p role="alert">버전이 바뀌었습니다. 닫고 다시 비교해 주세요.</p>` : html`
          ${choices.length > 1 && html`<label>비교 기준
            <select value=${opened.version.kind} onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
              const option = choices.find((choice) => choice.kind === e.currentTarget.value)
              if (option) props.choose(option)
            }}>
              ${choices.map((option) => html`<option key=${option.kind} value=${option.kind}>${option.name}</option>`)}
            </select>
          </label>`}
          ${props.conflict && html`<p className="pb-plan-note">다른 곳에서 저장한 변경도 차이에 포함됩니다. 이 비교에서는 초안과 저장본 모두 그대로 유지됩니다.</p>`}
          <p><strong>${opened.version.name}</strong> · ${summary(before)}</p>
          <p><strong>${props.dirty ? '현재 초안' : '현재 저장본'}</strong> · ${summary(draft)}</p>
          ${settings.length > 0 && html`<p>바뀐 설정 · ${settings.join(' · ')}</p>`}
          ${(edits.added.length > 0 || edits.removed.length > 0 || edits.modified.length > 0) && html`
            <h3 className="pb-sheet-title">기준에서 현재까지 바뀐 연결</h3>
            <${ConnectionChanges} before=${before} patch=${draft} groups=${props.groups} ...${edits} />
          `}
          ${!props.conflict && props.compare && props.dirty && (resetToSaved || opened.version.kind === 'empty') && html`
            <button type="button" className="pb-btn" data-testid="pb-version-compare"
              aria-expanded=${testing} onClick=${() => setTesting(!testing)}>
              ${testing ? '전후 시험 접기' : '같은 사건으로 전후 시험'}
            </button>
            ${testing && html`
              <${ErrorBoundary} label="변경 전후 시험" severity="recoverable">
                <${Suspense} fallback=${html`<p role="status">시험할 사건을 확인하고 있습니다.</p>`}>
                  <${preview.Component} ...${props.compare} before=${before} baseline=${opened.version.name}
                    draft=${{ ...draft, toml: opened.current }} />
                <//>
              <//>
            `}
          `}
          ${[
            { name: '기준', doc: before, revision: comparingSaved ? before.revision : null },
            { name: '현재', doc: draft, revision: props.dirty ? null : stored?.revision },
          ].map(({ name, doc, revision }) => html`
            <details key=${name}><summary>${name} 문서 보기</summary>
              ${revision && html`<p className="pb-plan-note">저장 버전 <code>${revision}</code></p>`}
              <pre className="pb-plan-answer">${renderPatchToml(doc)}</pre>
            </details>
          `)}
          ${!version?.compareOnly && (resetToSaved
            ? html`<p className="pb-plan-note">저장본으로 되돌리면 이 패치에서 저장하지 않은 변경을 모두 버립니다. 서버에 저장된 설정은 그대로입니다.</p>`
            : html`<p className="pb-plan-note">복원하면 현재 초안을 비교 기준으로 바꿉니다. ${before.enabled
              ? '복원 후 저장하면 패치가 켜집니다.' : '복원 후 저장하면 패치가 꺼집니다.'} 실제로 전달된 신호나 그룹 배정은 그대로입니다.
              이 탭의 비교 기록은 새로고침하거나 로그아웃하면 사라집니다.</p>`)}
          <footer>
            ${!version?.compareOnly && html`
              <button type="button" className="pb-btn" disabled=${props.disabled} onClick=${restore}>
                ${resetToSaved ? '저장본으로 되돌리기' : '기준을 초안으로 복원'}
              </button>
            `}
            <button type="button" className="pb-btn pb-btn--primary" onClick=${close}>현재 내용 유지</button>
          </footer>
        `}
      </div>
    </dialog>
  `
}
