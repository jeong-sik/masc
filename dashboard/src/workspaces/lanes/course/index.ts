import { useLayoutEffect, useMemo, useRef, useState } from 'react'
import { authSession, sessionEpoch } from '../../../core/auth'
import { NAV_SUBTAB_COPY, resolveCopy } from '../../../lib/copy'
import { html } from '../../../lib/html'
import { patchbayCoursePath, patchbayManualPath, patchbayPath, patchbayPracticePath, patchbayRecipePath, patchbayStudyPath } from '../../../routes/paths'
import type { WorkspaceViewProps } from '../../types'
import { modules, recipes, type Part, type Recipe } from '../recipes/catalog'
import { empty } from '../recipes/filters'
import { Guide } from '../recipes/guide'
import { activity } from './activity'
import { Comparison } from './comparison'
import { PatchDiagram } from './diagram'
import { Exercise } from './exercise'
import { JudgeOrder } from './judge-order'
import { Laboratory } from './laboratory'
import { byId, LessonList, ModulePlan, PracticeList } from './library'
import { useProgress } from './progress'
import { toggled } from './requirements'
import { lessons } from './syllabus'
import { StudyPage } from './study'
import { WiringInventory } from './wiring-inventory'
import '../patchbay-theme.css'
import '../patchbay-menus.css'
import '../recipes/recipes.css'
import './course.css'
import './planning.css'
import './diagram.css'

const contents = {
  lessons: `추천 ${lessons.length}강`,
  practice: `업무별 실습 ${recipes.length}`,
  modules: `모듈 지도 ${Object.keys(modules).length}`,
}
type Section = keyof typeof contents
const menu = Object.keys(contents) as Section[]
const judgeExamples = recipes.filter(recipe => recipe.reference?.judgeOrder)

function Lesson({ recipe, complete, solved }: {
  readonly recipe: Recipe
  readonly complete: () => void
  readonly solved: boolean
}) {
  const page = useRef<HTMLDivElement>(null)
  const [selected, setSelected] = useState<ReadonlySet<string>>(() => new Set())
  const [none, setNone] = useState(false)
  const [stage, setStage] = useState<'predict' | 'result' | 'compare'>('predict')
  const [hoveredCableId, setHoveredCableId] = useState<string | null>(null)
  const jump = (part: 'question' | 'lab' | 'compare' | 'result') => {
    const target = page.current?.querySelector<HTMLElement>(`[data-part="${part}"]`)
    target?.focus({ preventScroll: true })
    target?.scrollIntoView?.({ block: 'start' })
  }
  const compare = () => {
    if (stage === 'compare') jump('compare')
    else setStage('compare')
  }
  const previousStage = useRef(stage)
  useLayoutEffect(() => {
    if (stage === 'compare') jump('compare')
    else if (stage === 'result' && previousStage.current === 'compare') jump('result')
    previousStage.current = stage
  }, [stage])
  const task = useMemo(() => activity(recipe), [recipe])
  const index = lessons.findIndex(item => item.id === recipe.id)
  const next = index < 0 ? undefined : lessons[index + 1]
  if (!task.ok) return html`<p role="alert">${task.reason}</p>`
  const toggleCable = (cableId: string) => {
    setSelected((prev) => {
      const nextSet = new Set(prev)
      if (nextSet.has(cableId)) nextSet.delete(cableId)
      else nextSet.add(cableId)
      return nextSet
    })
    setNone(false)
    setStage('predict')
  }
  const toggleNone = () => {
    setSelected(new Set())
    setNone((prev) => !prev)
    setStage('predict')
  }
  return html`
    <div className="pc-stack" data-testid="course-lesson" ref=${page}>
      <header className="pc-overview pc-stack">
        <small>${task.lesson ? `추천 ${index + 1}강 · ` : ''}${recipe.area} · 조합 ${recipe.id}${solved && ' · 풀이 완료'}</small>
        <h2>${task.lesson?.title ?? recipe.title}</h2>
        <p>${task.lesson?.explain ?? '아래 업무에서 규칙과 판단, 실행을 구분해 보세요. 들어온 신호를 어떤 역할에 알릴지 배선을 보고 예측합니다.'}</p>
        <small>가상 명단으로 경로 조건만 확인합니다. 실제 수신, 모델 응답, 업무 처리는 발생하지 않습니다.</small>
        <div className="pc-actions pc-shortcuts">
          <button className="pb-btn" type="button" onClick=${() => jump('question')}>문제 보기 ↓</button>
          <button className="pb-btn" type="button" onClick=${() => jump('lab')}>배선 실습 ↓</button>
        </div>
      </header>
      ${recipe.reference?.judgeOrder && html`<${JudgeOrder} id=${recipe.id}
        url=${recipe.reference.url} observed=${recipe.reference.observed} example=${recipe.reference.judgeOrder} />`}
      ${stage === 'compare' ? html`
        <${Comparison} task=${task} back=${() => setStage('result')} />
      ` : html`<${PatchDiagram}
        task=${task}
        selected=${selected}
        checked=${stage === 'result'}
        hoveredCableId=${hoveredCableId}
        onToggleCable=${toggleCable}
        onHoverCable=${setHoveredCableId}
      />`}
      <div className="pc-columns">
        <section className="pc-box">
          <h3>${task.lesson ? recipe.title : '업무 순서'}</h3>
          <${Guide} recipe=${recipe} />
        </section>
        <${Exercise}
          task=${task}
          selected=${selected}
          none=${none}
          checked=${stage !== 'predict'}
          hoveredCableId=${hoveredCableId}
          onToggleCable=${toggleCable}
          onToggleNone=${toggleNone}
          onHoverCable=${setHoveredCableId}
          onCheckedChange=${(checked: boolean) => setStage(checked ? 'result' : 'predict')}
          compare=${compare}
          complete=${complete}
        />
      </div>
      <${Laboratory} task=${task} />
      <section className="pc-box pc-stack">
        <h3>내 작업공간에서 확인하기</h3>
        <p>실제 패치베이에서 이 조합의 설명만 엽니다. 예시 배선과 명단은 넘어가지 않습니다. 현재 출력과 수신자를 다시 고르세요.</p>
        <a className="pb-btn" href=${'#' + patchbayRecipePath(recipe.id)} target="_blank" rel="noopener">
          작업공간에서 조합 ${recipe.id} 보기 ↗
        </a>
      </section>
      <nav className="pc-actions" aria-label="강의 이동">
        <a className="pb-btn" href=${'#' + patchbayCoursePath()}>강좌 목록으로</a>
        ${next && html`<a className="pb-btn pb-btn--primary" href=${'#' + patchbayCoursePath(next.id)}>다음 강의 · ${next.title} →</a>`}
      </nav>
    </div>
  `
}

function Course({ id, storageKey }: { readonly id?: string; readonly storageKey: string | null }) {
  const { solved, complete, local, reset } = useProgress(storageKey)
  const [section, select] = useState<Section>(() =>
    id && byId.has(id) && !lessons.some(item => item.id === id) ? 'practice' : 'lessons')
  const [filter, update] = useState(empty)
  const [selected, plan] = useState<ReadonlySet<Part>>(() => new Set<Part>())
  const [chosen, choose] = useState<ReadonlySet<string>>(() => new Set())
  const [confirming, confirm] = useState(false)
  const head = useRef<HTMLHeadingElement>(null)
  const actions = useRef<HTMLElement>(null)
  const previous = useRef(id)
  const recommendation = lessons.find(l => !solved.has(l.id))
  const count = lessons.filter(l => solved.has(l.id)).length
  const current = id === undefined ? undefined : byId.get(id)
  useLayoutEffect(() => {
    const last = previous.current
    previous.current = id
    const entry = !id && last && byId.has(last)
      ? head.current?.closest('.pc-main')?.querySelector<HTMLAnchorElement>(`[data-lesson="${last}"]`)
      : null
    const target = entry ?? head.current
    target?.focus()
    confirm(false)
  }, [id])
  const show = (target: Section) => {
    select(target)
    const tab = actions.current?.querySelector<HTMLButtonElement>(`[data-section="${target}"]`)
    tab?.focus({ preventScroll: true })
    tab?.scrollIntoView?.({ block: 'start' })
  }
  const selection = {
    chosen,
    clear: () => {
      choose(new Set())
      if (section === 'modules') show('modules')
    },
    toggle: (key: string) => choose(previous => toggled(previous, key)),
    include: (ids: readonly string[], enabled: boolean) => choose(previous => {
      const next = new Set(previous)
      for (const id of ids) {
        if (enabled) next.add(id)
        else next.delete(id)
      }
      return next
    }),
  }
  const open = (part?: Part) => {
    if (part) update({ ...empty, part })
    show('practice')
  }

  return html`
    <section className="pb-root pb-recipes pc-course" data-testid="patchbay-course">
      <div className="pc-main pc-stack">
        <header className="pc-head">
          <h1 ref=${head} tabIndex=${-1}>${resolveCopy(NAV_SUBTAB_COPY.course)}</h1>
          <nav className="pc-actions" aria-label="강좌 탐색">
            ${id !== undefined && html`<a className="pb-btn" href=${'#' + patchbayCoursePath()}>‹ 강좌 목록</a>`}
            <a className="pb-btn" href=${'#' + patchbayStudyPath(current?.id)}>업무 성과 비교</a>
            ${current
              ? html`<a className="pb-btn" href=${'#' + patchbayRecipePath(current.id)} target="_blank" rel="noopener">
                  실제 조합 ${current.id} 보기 ↗
                </a>`
              : html`<a className="pb-btn" href=${'#' + patchbayPath()}>패치베이 열기</a>`}
          </nav>
        </header>
        ${id !== undefined ? current
          ? html`<${Lesson} key=${current.id} recipe=${current} solved=${solved.has(current.id)} complete=${() => complete(current.id)} />`
          : html`<p role="alert">강의를 찾지 못했습니다. 강좌 목록에서 다시 선택하세요.</p>`
          : html`
          ${section === 'lessons' && html`<div className="pc-overview pc-intro">
            <div className="pc-stack">
              <h2>신호가 들어오면 어디로 갈까요?</h2>
              <p>코드 검수, 시장 분석, 장기 투자, 연구와 생활 비서 등에서 신호가 전달될 곳을 예측하고 배선을 바꿔 보세요. 실습에는 가상 명단을 씁니다.</p>
              <div className="pc-actions">
                ${recommendation ? html`<a data-testid="course-start" className="pb-btn pb-btn--primary"
                  href=${'#' + patchbayCoursePath(recommendation.id)}>
                  ${count ? '이어서 풀기' : '첫 강의 시작'} · ${recommendation.title} →
                </a>` : html`<strong>추천 강의를 모두 풀었습니다.</strong>`}
                ${judgeExamples.map(item => html`<a key=${item.id} className="pb-btn"
                  href=${'#' + patchbayCoursePath(item.id)} data-lesson=${item.id}>${item.id} · 모델 심판 실습 →</a>`)}
              </div>
            </div>
            <div className="pc-stack pc-progress">
              <strong>추천 강의 ${count} / ${lessons.length} 완료</strong>
              <progress value=${count} max=${lessons.length} aria-label="추천 강의 진도" />
              <small>전체 ${recipes.length}문제 중 ${solved.size}개 정답 · ${local ? '이 브라우저에 진도 저장' : '진도는 현재 화면에서만 유지'}</small>
              ${solved.size > 0 && html`<div className="pc-actions">
                ${confirming ? html`
                  <button type="button" className="pb-btn" onClick=${() => { reset(); confirm(false) }}>이 계정의 진도 지우기</button>
                  <button type="button" className="pb-btn" onClick=${() => confirm(false)}>취소</button>
                ` : html`<button type="button" className="pb-btn" onClick=${() => confirm(true)}>진도 초기화</button>`}
              </div>`}
            </div>
          </div>`}
          <nav ref=${actions} className="pc-actions pc-menu" aria-label="강좌 둘러보기">
            ${menu.map(key => html`
              <button key=${key} type="button" className="pb-btn" data-section=${key}
                aria-pressed=${key === section} onClick=${() => select(key)}>${contents[key]}</button>
            `)}
          </nav>
          ${section === 'lessons' && html`<${LessonList} solved=${solved} />`}
          ${section === 'practice' && html`<${PracticeList} solved=${solved} filter=${filter} update=${update}
            selection=${selection} compare=${() => show('modules')} />`}
          ${section === 'modules' && html`<${WiringInventory} chosen=${chosen} />`}
          ${section === 'modules' && html`<${ModulePlan} selected=${selected} select=${plan} open=${open}
            selection=${selection} />`}
          <aside className="pc-box pc-stack">
            <h3>랙에서 손으로 연결해 보기</h3>
            <p>실습용 랙을 새 탭에서 엽니다. 여기에서 푼 문제와 실습용 랙의 배선은 따로 관리합니다.</p>
            <div className="pc-actions">
              <a className="pb-btn" href=${'#' + patchbayPracticePath('course-1')} target="_blank" rel="noopener">첫 배선 실습 ↗</a>
              <a className="pb-btn" href=${'#' + patchbayPracticePath('course-2')} target="_blank" rel="noopener">도구 성공·실패 실습 ↗</a>
              <a className="pb-btn" href=${'#' + patchbayPracticePath('example')} target="_blank" rel="noopener">완성 예시 ↗</a>
              <a className="pb-btn" href=${'#' + patchbayPracticePath('it-studio')} target="_blank" rel="noopener">서버 템플릿 ↗</a>
              <a className="pb-btn" href=${'#' + patchbayManualPath('resources')} target="_blank" rel="noopener">사용 매뉴얼 ↗</a>
            </div>
          </aside>
          <p>업무 조합은 설계 예시입니다. 공개 자료가 있는 경우 관찰한 절차와 시험할 조건을 강의에 따로 표시합니다. 실제 기업의 MASC 사용 기록은 포함하지 않습니다.</p>
        `}
      </div>
    </section>
  `
}

export function PatchbayCourse({ route }: WorkspaceViewProps) {
  const session = authSession.value
  if (route.query.study === 'outcomes') {
    return html`<${StudyPage} key=${sessionEpoch.value} id=${route.query.lesson} />`
  }
  // Each graded revision has its own token. Keep the account key stable
  // so a new exercise does not reset progress for the rest of the course.
  const key = session.kind === 'signed_in'
    ? 'dashboard:patchbay-course:v1:' + JSON.stringify([session.workspaceId, session.accountId]) : null
  return html`<${Course} key=${key} storageKey=${key} id=${route.query.lesson} />`
}
