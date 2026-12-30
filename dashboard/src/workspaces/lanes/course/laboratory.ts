import { useLayoutEffect, useRef, useState } from 'react'
import { html } from '../../../lib/html'
import type { PatchbayPatch } from '../../../patchbay/patchbay-model'
import { Composer, type Selections } from '../recipes/composer'
import { CopyText } from '../recipes/guide'
import { ports, type Activity } from './activity'

const trial = { kind: 'example' } as const

/** Keep this lab out of the rack's draft store, even when the reader is an
 * administrator. The only output is disabled TOML held by this component. */
export function Laboratory({ task }: { readonly task: Activity }) {
  const [selections, remember] = useState<Selections | null>(null)
  const [editing, edit] = useState<'all' | 'guided' | null>(null)
  const [draft, show] = useState<PatchbayPatch | null>(null)
  const start = useRef<HTMLButtonElement>(null)
  const title = useRef<HTMLHeadingElement>(null)
  useLayoutEffect(() => {
    if (editing) {
      title.current?.focus({ preventScroll: true })
      title.current?.scrollIntoView?.({ block: 'start' })
    } else if (selections) start.current?.focus()
  }, [editing, draft, selections])
  return html`
    <section className="pc-box pc-stack" aria-label="배선 실습">
      <h3 tabIndex=${-1} ref=${title} data-part="lab">${draft ? '꺼진 예시 초안' : '직접 배선 바꾸기'}</h3>
      <p>강의의 예시 배선으로 시작합니다. 위의 조건 비교에서 바꾼 값은 이 실습에 적용되지 않습니다. 예시 초안은 서버에 저장되지 않고 이 강의를 나가면 사라집니다.</p>
      ${!editing ? html`
        <div className="pc-actions">
          <button className="pb-btn" type="button" ref=${start} onClick=${() => edit('all')}>
            ${selections ? '이어서 실습하기' : '이 배선으로 실습하기'}
          </button>
          <button className="pb-btn pb-btn--primary" type="button" data-testid="recipe-wizard"
            onClick=${() => edit('guided')}>설정 마법사 →</button>
        </div>
      ` : html`
        <div className="pc-editor" hidden=${!!draft}>
          <${Composer} recipe=${task.recipe} guided=${editing === 'guided'} ports=${ports} panels=${[]} resume=${selections ?? task.selections}
            base=${null} taken=${[]} blocked=${null} trial=${trial} isAdmin=${false}
            back=${(current: Selections) => { remember(current); edit(null) }}
            onDraft=${(patch: PatchbayPatch) => show(patch)} />
        </div>
        ${draft && html`
          <div className="pc-actions">
            <button type="button" className="pb-btn" onClick=${() => show(null)}>배선 수정으로 돌아가기</button>
            <${CopyText} label="예시 TOML 복사" text=${draft.toml} />
          </div>
          <pre data-testid="course-draft">${draft.toml}</pre>
        `}
      `}
    </section>
  `
}
