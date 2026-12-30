import { useRef } from 'react'
import { html } from '../../../lib/html'
import { patchbayCoursePath } from '../../../routes/paths'
import { modules, recipes, type Part, type Recipe } from '../recipes/catalog'
import { CopyText } from '../recipes/guide'

export interface BusinessSelection {
  readonly chosen: ReadonlySet<string>
  readonly toggle: (id: string) => void
  readonly include: (ids: readonly string[], enabled: boolean) => void
  readonly clear: () => void
}

export const extensions = (recipe: Recipe) => recipe.parts.filter(part => modules[part][1] === '확장 제안')

export function toggled<T>(values: ReadonlySet<T>, item: T) {
  const next = new Set(values)
  if (next.has(item)) next.delete(item)
  else next.add(item)
  return next
}

const categories = ['별도 설정', '선택 설치', '외부 연동', '기본'] as const

/** Calculate from the entire selection. A search only limits the picker.
 * A module is counted once, but remains visible on every job using it. */
function requirements(chosen: ReadonlySet<string>, assumed: ReadonlySet<Part>) {
  const jobs = recipes.filter(r => chosen.has(r.id))
  const rows = jobs.map(recipe => ({
    recipe, missing: extensions(recipe).filter(key => !assumed.has(key)),
  }))
  const usedBy = new Map<Part, string[]>()
  for (const job of jobs) {
    for (const part of job.parts) {
      const ids = usedBy.get(part)
      if (ids) ids.push(job.id)
      else usedBy.set(part, [job.id])
    }
  }
  const parts = [...usedBy.keys()]
  const proposed = parts.filter(p => modules[p][1] === '확장 제안')
  const existing = categories.map(category => ({
    category, items: parts.filter(p => modules[p][1] === category),
  })).filter(group => group.items.length)
  const complete = rows.filter(row => row.missing.length === 0).length
  const shared = parts.filter(part => usedBy.get(part)!.length > 1)
  return { rows, existing, proposed, usedBy, complete, shared }
}

type Plan = ReturnType<typeof requirements>

function planText(plan: Plan, assumed: ReadonlySet<Part>) {
  const names = (parts: readonly Part[]) => parts.join(' · ') || '없음'
  return [
    'MASC 패치베이 · 업무별 필요 모듈',
    '강좌에서 비교한 설계 가정입니다. 실제 설치·권한·외부 연동은 별도 확인이 필요합니다.',
    ...plan.rows.map(({ recipe, missing }) =>
      `${recipe.id} ${recipe.title} — 남은 확장 제안 ${names(missing)}`),
    '',
    `구현 가정 · ${names(plan.proposed.filter(key => assumed.has(key)))}`,
    ...[...plan.usedBy].map(([part, ids]) => `[${modules[part][1]}] ${part} · 업무 ${ids.join(', ')}`),
  ].join('\n')
}

function Uses({ ids }: { readonly ids: readonly string[] }) {
  return html`<small>업무 ${ids.join(' · ')}</small>`
}

export function RequiredModules({ selection, assumed, setAssumed, chooseMore }: {
  readonly selection: BusinessSelection
  readonly assumed: ReadonlySet<Part>
  readonly setAssumed: (next: ReadonlySet<Part>) => void
  readonly chooseMore: () => void
}) {
  const list = useRef<HTMLUListElement>(null)
  const plan = requirements(selection.chosen, assumed)
  const { rows, existing, proposed, usedBy, complete, shared } = plan
  const pending = proposed.filter(key => !assumed.has(key))
  const remove = (id: string, index: number) => {
    if (rows.length === 1) return selection.clear()
    const controls = list.current?.querySelectorAll<HTMLButtonElement>('button')
    const target = controls?.[index + 1] ?? controls?.[index - 1]
    target?.focus()
    selection.toggle(id)
  }
  return html`
    <section className="pc-stack pc-requirements" aria-label="모듈 지도">
      <div className="pc-box pc-stack">
        <h3>선택한 업무 ${rows.length}개에 필요한 모듈 ${usedBy.size}개</h3>
        ${rows.length > 1 && html`<p><b>둘 이상의 업무에서 사용</b> · ${shared.join(' · ') || '없음'}</p>`}
        <p>구현했다고 가정할 기능을 선택하면 각 업무에 남은 확장 제안이 바뀝니다. 실제 설치나 권한은 따로 확인하세요.</p>
        <div className="pc-actions">
          <button type="button" className="pb-btn" onClick=${chooseMore}>업무 더 고르기</button>
          <${CopyText} label="비교 결과 복사" text=${planText(plan, assumed)} />
          <button type="button" className="pb-btn" onClick=${selection.clear}>선택 해제하고 전체 보기</button>
        </div>
        <small>구현 가정은 전체 지도와 공유합니다. 업무 선택과 가정은 강좌를 떠나거나 새로 고치면 사라집니다.</small>
      </div>
      <div className="pc-plan-summary" role="status" aria-label="선택 업무 집계" data-covered=${complete}
        data-jobs=${rows.length} data-pending=${pending.length}>
        <strong>남은 확장 제안이 없는 업무 ${complete} / ${rows.length}</strong>
        <small>남은 제안 ${pending.length}개 · 구현 가정 ${proposed.length - pending.length}개</small>
      </div>
      <div className="pc-columns">
        <div className="pc-box pc-stack">
          <h3>확장 제안 · ${proposed.length}개</h3>
          ${!proposed.length && html`<p>이 업무에는 제안 단계의 모듈이 없습니다. 아래에서 필요한 설정과 연동을 확인하세요.</p>`}
          ${proposed.map(part => {
            const ids = usedBy.get(part)!
            const last = rows.filter(r => r.missing.length === 1 && r.missing[0] === part)
            return html`<label key=${part} className="pc-assume">
              <input type="checkbox" checked=${assumed.has(part)} aria-label=${part + ' 구현 가정'}
                onChange=${() => setAssumed(toggled(assumed, part))} />
              <span>
                <b>${part}</b> · ${ids.length}개 업무
                <${Uses} ids=${ids} />
                ${last.length > 0 && html`<small className="pc-last">이 항목만 남은 업무 ${last.map(r => r.recipe.id).join(' · ')}</small>`}
                <small>${modules[part][2]}</small>
              </span>
            </label>`
          })}
        </div>
        <div className="pc-box pc-stack">
          <h3>업무별로 남은 확장 제안</h3>
          <ul ref=${list} className="pc-job-list" aria-label="선택한 업무">
            ${rows.map(({ recipe, missing }, index) => html`
              <li key=${recipe.id} data-job=${recipe.id} data-missing=${missing.length}>
                <div>
                  <a href=${'#' + patchbayCoursePath(recipe.id)} data-lesson=${recipe.id}>${recipe.id} · ${recipe.title} →</a>
                  <p>${missing.join(' · ') || '남은 제안 없음'}</p>
                </div>
                <button type="button" className="pb-btn" aria-label=${`${recipe.id} ${recipe.title} 선택 해제`}
                  onClick=${() => remove(recipe.id, index)}>해제</button>
              </li>
            `)}
          </ul>
        </div>
      </div>
      <div className="pc-categories">
        ${existing.map(({ category, items }) => html`<section key=${category} className="pc-box" aria-label=${category}>
          <h3>${category} · ${items.length}개</h3>
          ${items.map(part => html`<details key=${part}>
            <summary>${part}<${Uses} ids=${usedBy.get(part)!} /></summary>
            <p>${modules[part][2]}</p>
          </details>`)}
        </section>`)}
      </div>
    </section>
  `
}
