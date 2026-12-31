/**
 * Knowledge › Skills: the instructions a Keeper reads for one kind of work, and
 * the editor of each SKILL.md.
 *
 * The list is GraphQL `Query.skills`. The text is read, checked and saved through
 * /api/v1/skills/editor/*, by admins.
 */

import '../../styles/features/skills-split.css'
import { html } from '../../lib/html'
import { canManageWorkspaceContent } from '../../core/auth'
import { NAV_SUBTAB_COPY, resolveCopy } from '../../lib/copy'
import { useEpochAdvance } from '../../lib/use-epoch-advance'
import { shouldIgnoreListShortcut } from '../../lib/list-keyboard-shortcuts'
import { Suspense, useEffect, useId, useMemo, useRef, useState, type SyntheticEvent } from 'react'
import { BookOpen, Search, Store } from 'lucide-react'
import { graphql } from 'relay-runtime'
import type { SkillsTabQuery, SkillsTabQuery$data } from '../../__generated__/SkillsTabQuery.graphql'
import { fetchRelayQuery } from '../../core/relay-environment'
import { decodeFailed, type ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { ReadState } from '../../components/common/read-state'
import { SplitHandle, useSplitSize } from '../../components/primitives'
import { useFollowedReads } from '../../core/followed-reads'
import { useLateRead } from '../../core/late-read'
import { noticeNamesFor, type ServerRead } from '../../core/observer-notice'
import {
  authSession,
  canAccessAdmin,
  canAccessMemberWorkspace,
  isEpochCurrent,
  markViewSynced,
  resourceCache,
  sessionEpoch,
} from '../../core'
import { SkillRejections, type SkillRejectionRow } from './skill-rejections'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { ErrorBoundary } from '../../components/common/error-boundary'
import { hasUnsavedMarketWork, marketWork } from './skill-marketplace-session'
import type { MarketplaceProps } from './skill-marketplaces'
import { skillKey, useSkillEditor, type Archive, type SkillReference } from './use-skill-editor'

const market = createPreloadableLazy<MarketplaceProps>(
  async () => (await import('./skill-marketplaces')).SkillMarketplaces,
)

const SKILLS_KEY = 'knowledge:skills'
/** The list reads again only when a notice names it. */
const SKILLS_READS: readonly ServerRead[] = ['skill_catalog']

interface SkillSummaryItem extends SkillReference {
  readonly description: string
  readonly body_bytes: number | null
}

interface SkillsApiPayload {
  readonly snapshot: {
    readonly snapshot_revision: string
    readonly skills: readonly SkillSummaryItem[]
    readonly shadows: Extract<SkillsTabQuery$data['skills'], { __typename: 'SkillCatalogReady' }>['shadows']
    readonly rejections: readonly SkillRejectionRow[]
  }
}

const skillsTabQuery = graphql`
  query SkillsTabQuery {
    skills {
      __typename
      ... on SkillCatalogReady {
        snapshotRevision
        surfaces {
          __typename
          ... on SkillInstructionSurface {
            reference {
              identity {
                sourceId
                packageId
                name
              }
              contentRevision
            }
            bodyBytes
          }
          ... on SkillUnavailableSurface {
            reference {
              identity {
                sourceId
                packageId
                name
              }
              contentRevision
            }
            error
          }
        }
        shadows {
          winner {
            sourceId
            packageId
            name
          }
        }
        rejections {
          sourceId
          packageId
          kind
          diagnostics
        }
      }
      ... on SkillCatalogUnready {
        state
      }
    }
  }
`

function mapSkillsCatalogData(
  data: SkillsTabQuery$data['skills'] | null | undefined,
): Result<SkillsApiPayload, ApiError> {
  if (!data) {
    return err(decodeFailed('Query.skills 응답이 비었습니다.', 'invalid_skills_catalog'))
  }
  switch (data.__typename) {
    case 'SkillCatalogReady': {
      if (!Array.isArray(data.surfaces)) {
        return err(decodeFailed('Query.skills: "surfaces"는 배열이어야 합니다.', 'invalid_skills_catalog'))
      }
      if (!Array.isArray(data.shadows)) {
        return err(decodeFailed('Query.skills에서 이름 우선순위를 읽지 못했습니다.', 'invalid_skills_catalog'))
      }
      const skills: SkillSummaryItem[] = []
      for (const surface of data.surfaces) {
        switch (surface.__typename) {
          case 'SkillInstructionSurface':
            skills.push({
              identity: {
                source_id: surface.reference.identity.sourceId,
                package_id: surface.reference.identity.packageId,
                name: surface.reference.identity.name,
              },
              content_revision: surface.reference.contentRevision,
              description: '',
              body_bytes: surface.bodyBytes,
            })
            break
          case 'SkillUnavailableSurface':
            skills.push({
              identity: {
                source_id: surface.reference.identity.sourceId,
                package_id: surface.reference.identity.packageId,
                name: surface.reference.identity.name,
              },
              content_revision: surface.reference.contentRevision,
              description: surface.error,
              body_bytes: null,
            })
            break
          default: {
            const _: '%other' = surface.__typename
            return err(decodeFailed(`알 수 없는 SkillSurface 분기: ${String(_)}`, 'invalid_skills_catalog'))
          }
        }
      }
      return ok({
        snapshot: {
          snapshot_revision: data.snapshotRevision,
          skills,
          shadows: data.shadows,
          rejections: data.rejections,
        },
      })
    }
    case 'SkillCatalogUnready': {
      switch (data.state) {
        case 'INVALID_WORKSPACE':
          return err({
            kind: 'server',
            status: 200,
            code: 'skill_catalog_unready',
            message: '서버의 작업 폴더가 올바르지 않아 스킬을 읽을 수 없습니다.',
            retryable: false,
          })
        case 'NOT_REGISTERED':
        case 'UNINITIALIZED':
          return err({
            kind: 'server',
            status: 200,
            code: 'skill_catalog_unready',
            message: '서버가 스킬 목록을 아직 만들지 않았습니다. runtime.toml을 읽은 뒤에 만듭니다.',
            retryable: true,
          })
        default: {
          const _: '%future added value' = data.state
          return err(decodeFailed(`알 수 없는 SkillCatalogUnreadyState 값: ${String(_)}`, 'invalid_skills_catalog'))
        }
      }
    }
    default: {
      const _: '%other' = data.__typename
      return err(decodeFailed(`알 수 없는 SkillCatalog 분기: ${String(_)}`, 'invalid_skills_catalog'))
    }
  }
}

async function fetchSkillsCatalog(signal: AbortSignal): Promise<Result<SkillsApiPayload, ApiError>> {
  const res = await fetchRelayQuery<SkillsTabQuery>(skillsTabQuery, {}, { signal })
  if (!res.ok) return res
  return mapSkillsCatalogData(res.value.skills)
}

const refreshSkills = () =>
  resourceCache.fetch<SkillsApiPayload>(SKILLS_KEY, fetchSkillsCatalog, { reason: 'manual' })

const readSkills = (reason: 'mount' | 'sse') =>
  canAccessMemberWorkspace(authSession.peek())
    ? resourceCache.fetch<SkillsApiPayload>(
        SKILLS_KEY,
        fetchSkillsCatalog,
        { ttlMs: 20_000, topics: noticeNamesFor(SKILLS_READS), reason },
      )
    : Promise.resolve(null)

// Render only the Markdown after SKILL.md's two whole-line delimiters.
// Leave an incomplete draft intact. The editor and API always use the full
// source, and only the server interprets YAML or decides what can be invoked.
function instructionMarkdown(source: string): string {
  if (!source.startsWith('---\n') && !source.startsWith('---\r\n')) return source
  const close = /\n---\r?(?:\n|$)/.exec(source)
  return close ? source.slice(close.index + close[0].length) : source
}

function SkillHistory({ skill, history }: { readonly skill: SkillReference; readonly history: Archive }) {
  return html`
    <div role="status" style=${{ overflowWrap: 'anywhere' }}>
      ${history.previous_body_root === 'workspace'
        ? '이전 원문을 작업 공간에 보관했습니다.'
        : `이전 원문을 ${skill.identity.source_id} 소스 폴더에 보관했습니다.`}
      <code className="mono" style=${{ display: 'block', whiteSpace: 'normal', userSelect: 'all' }}>${history.previous_body_path}</code>
    </div>
  `
}

export function SkillsTab() {
  const session = authSession.value
  const canReadMember = canAccessMemberWorkspace(session)
  const canEdit = canAccessAdmin(session)
  const epoch = sessionEpoch.value
  const [marketEpoch, setMarketEpoch] = useState<number | null>(() =>
    marketWork.peek().kind === 'idle' ? null : epoch)
  const canManageMarkets = canManageWorkspaceContent(session)
  const marketsOpen = canManageMarkets && marketEpoch === epoch
  const errId = useId()
  const skillsSplitRef = useRef<HTMLDivElement>(null)
  const { size: skillsListWidth, setSize: setSkillsListWidth } = useSplitSize({
    id: 'knowledge-skills',
    defaultSize: 320,
    min: 240,
    max: 520,
  })
  const editor = useSkillEditor(epoch, canEdit, refreshSkills)
  const { selectedSkill, draft, open: handleOpenSkill, unpublishedSkills } = editor
  const mountedRef = useRef(true)

  useEffect(() => {
    mountedRef.current = true
    return () => { mountedRef.current = false }
  }, [])

  const skillsObs = resourceCache.observeKeepingLastValue<SkillsApiPayload>(SKILLS_KEY).value
  const skillsLate = useLateRead(skillsObs)

  useFollowedReads(SKILLS_READS, () => {
    void readSkills('sse').then(() => {
      if (mountedRef.current && isEpochCurrent(epoch)) markViewSynced()
    })
  })

  useEffect(() => { void readSkills('mount') }, [epoch, canReadMember])

  const [search, setSearch] = useState('')
  useEpochAdvance(epoch, () => setSearch(''))
  const snapshot = skillsObs.kind === 'value' ? skillsObs.data.snapshot : null
  const catalog = snapshot?.skills
  // The server elects one identity per shared name, irrespective of search,
  // display order or whether the entry's body is currently available.
  const preferred = useMemo(() => {
    const entries = new Map<string, SkillSummaryItem>()
    if (!snapshot?.shadows.length) return entries
    const winners = new Map(snapshot.shadows.map(({ winner }) => [winner.name, winner] as const))
    for (const entry of snapshot.skills) {
      const { name, package_id, source_id } = entry.identity
      const winner = winners.get(name)
      if (winner && winner.sourceId === source_id && winner.packageId === package_id) entries.set(name, entry)
    }
    return entries
  }, [snapshot])
  const preferredEntry = selectedSkill && preferred.get(selectedSkill.identity.name)
  const term = search.trim().toLowerCase()
  const skillsList = useMemo(() => {
    if (!catalog) return []
    if (!term) return catalog
    return catalog.filter(({ identity }) =>
      [identity.name, identity.package_id, identity.source_id].some(value => value.toLowerCase().includes(term)))
  }, [catalog, term])
  const rootRef = useRef<HTMLDivElement>(null)

  useEffect(() => {
    if (marketsOpen || !canReadMember || !canEdit || skillsList.length === 0) return
    const onKeyDown = (event: KeyboardEvent) => {
      if (shouldIgnoreListShortcut(event)) return
      const currentKey = selectedSkill ? skillKey(selectedSkill) : ''
      const currentIdx = currentKey
        ? skillsList.findIndex((s) => skillKey(s) === currentKey)
        : -1
      let nextIdx: number | null = null
      if (event.code === 'KeyJ' || event.key === 'j' || event.key === 'ArrowDown') {
        nextIdx = currentIdx < 0 ? 0 : Math.min(skillsList.length - 1, currentIdx + 1)
      } else if (event.code === 'KeyK' || event.key === 'k' || event.key === 'ArrowUp') {
        nextIdx = currentIdx <= 0 ? 0 : currentIdx - 1
      } else if (event.key === 'Home') {
        nextIdx = 0
      } else if (event.key === 'End') {
        nextIdx = skillsList.length - 1
      }
      if (nextIdx === null) return
      const nextSkill = skillsList[nextIdx]
      if (!nextSkill) return
      event.preventDefault()
      const nextKey = skillKey(nextSkill)
      const buttons = rootRef.current?.querySelectorAll<HTMLButtonElement>('button[data-skill-key]')
      const targetBtn = buttons ? Array.from(buttons).find((btn) => btn.dataset.skillKey === nextKey) : undefined
      targetBtn?.scrollIntoView?.({ block: 'nearest' })
      if (nextKey !== currentKey) {
        void handleOpenSkill(nextSkill)
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [marketsOpen, canReadMember, canEdit, skillsList, selectedSkill, handleOpenSkill])

  return html`
    <div ref=${rootRef} className="kn-scroll-body" data-testid="knowledge-skills-tab">
      <h1 className="sr-only">${resolveCopy(NAV_SUBTAB_COPY.skills)}</h1>
      ${canManageMarkets && html`
        <div className="sm-switch" role="group" aria-label="스킬 보기">
          <button type="button" className="btn-ghost" aria-pressed=${!marketsOpen}
            onClick=${() => setMarketEpoch(null)}><${BookOpen} size=${16} aria-hidden="true" /> 스킬 목록</button>
          <button type="button" className="btn-ghost" aria-pressed=${marketsOpen}
            onClick=${() => setMarketEpoch(epoch)}><${Store} size=${16} aria-hidden="true" /> 마켓플레이스</button>
          ${!marketsOpen && hasUnsavedMarketWork(marketWork.value) && html`
            <span role="status">${marketWork.value.kind === 'saving' ? '저장 중' : '미저장 변경'}</span>
          `}
        </div>
      `}
      ${marketsOpen && html`
        <${ErrorBoundary} label="마켓플레이스" severity="recoverable" resetKey=${epoch}>
          <${Suspense} fallback=${html`<p role="status">마켓플레이스를 여는 중…</p>`}>
            <${market.Component} key=${epoch} epoch=${epoch} refreshSkills=${refreshSkills} />
          <//>
        <//>
      `}

      ${canEdit && unpublishedSkills.map(({ key, skill, reason, history }) => html`
        <div key=${key} role="alert" className="ap-error sev-warn">
          ${`‘${skill.identity.name}’ 스킬을 저장했지만 아직 발행하지 못했습니다. Keeper는 새 글을 읽지 못합니다. ${reason}`}
          <p>편집한 글을 복사해 두세요. 원인을 해결하고 masc-tui에서 <code>/skill refresh</code>를 실행하세요. 목록을 새로고침한 뒤 다시 여세요.</p>
          <${SkillHistory} skill=${skill} history=${history} />
        </div>
      `)}
      ${canEdit && editor.unsaved.map(({ id, skill, error, history, source }) => html`
        <details key=${id} className="ap-disclosure">
          <summary>${skill.identity.name} · 저장을 확인하지 못한 초안</summary>
          <p>${error}</p>
          ${history && html`<${SkillHistory} skill=${skill} history=${history} />`}
          <p>화면을 떠나기 전에 아래 글을 복사해 두세요.</p>
          <textarea readOnly rows=${6} aria-label=${`${skill.identity.name} 저장 요청 원문`}
            value=${source} className="mono" style=${{ width: '100%' }} />
          <button type="button" className="btn-ghost" onClick=${() => editor.dismiss(id)}>이 초안 닫기</button>
        </details>
      `)}
      ${canReadMember && !marketsOpen && html`
        <div
          ref=${skillsSplitRef}
          className="rt-skills-split"
          style=${{ '--skills-list-w': `${skillsListWidth}px` } as Record<string, string>}
        >
          <div className="wka-card kn-skill-catalog">
            <div className="wka-h">
              <h3>스킬 목록</h3>
              ${catalog && html`<span className="tnum" aria-live="polite">
                ${term ? `${skillsList.length} / ${catalog.length}` : catalog.length}개
              </span>`}
            </div>
            <label className="kn-skill-search">
              <${Search} size=${16} aria-hidden="true" />
              <input className="kn-input" type="search" aria-label="스킬 이름, 폴더 또는 출처 검색"
                placeholder="이름, 폴더 또는 출처 검색" value=${search}
                onInput=${(e: SyntheticEvent<HTMLInputElement>) => setSearch(e.currentTarget.value)} />
            </label>
            ${skillsObs.kind === 'value' && html`
              <${SkillRejections} rows=${skillsObs.data.snapshot.rejections} />
            `}
            <div className="kn-skill-results">
              ${catalog && !skillsList.length && html`<div className="dtable-absent">
                ${term ? '검색 결과가 없습니다.' : '발행된 스킬이 없습니다.'}
              </div>`}
              ${skillsList.map(s => {
                const { name, package_id, source_id } = s.identity
                const namedFolder = package_id !== name
                const winner = preferred.get(name)
                return html`<button type="button" key=${skillKey(s)} className="btn-ghost kn-skill-row"
                  data-skill-key=${skillKey(s)} aria-current=${skillKey(selectedSkill) === skillKey(s) ? 'true' : undefined}
                  disabled=${!canEdit} onClick=${() => void handleOpenSkill(s)}>
                  <span className="kn-skill-name">
                    <bdi className="mono">${name}</bdi>
                    ${winner && html`<small>출처 <bdi>${source_id}</bdi></small>`}
                    ${namedFolder && html`<small>폴더 <bdi>${package_id}</bdi></small>`}
                  </span>
                  <span className="kn-skill-meta">
                    ${winner && html`<span className=${s === winner ? 'kn-skill-first' : 'kn-skill-shadow'}>
                      ${s === winner ? '기본' : '가려짐'}
                    </span>`}
                    <span className="mono tnum">${s.body_bytes !== null ? `${s.body_bytes}B` : '오류'}</span>
                  </span>
                </button>`
              })}
            </div>
            <${ReadState}
              reads=${[{ label: '스킬 목록', observation: skillsObs, late: skillsLate }]}
              onReread=${refreshSkills}
            />
          </div>

          <${SplitHandle}
            id="knowledge-skills"
            orientation="vertical"
            value=${skillsListWidth}
            defaultSize=${320}
            min=${240}
            max=${520}
            cssVar="--skills-list-w"
            targetRef=${skillsSplitRef}
            onChange=${setSkillsListWidth}
            label="스킬 목록 너비 조절"
          />

          <div className="wka-card kn-skill-viewer">
            <div className="wka-h">
              <h3>${selectedSkill ? `SKILL.md · ${selectedSkill.identity.name}` : 'SKILL.md 뷰어 / 편집기'}</h3>
              ${canEdit && selectedSkill && html`
                <div>
                  <button type="button" className="btn-ghost" disabled=${draft === null}
                    aria-pressed=${draft !== null && !draft.reading} onClick=${editor.toggle}>
                    ${draft === null || draft.reading ? '원문' : '읽기'}
                  </button>
                  <button type="button" className="btn-ghost" disabled=${!draft || draft.busy} onClick=${editor.validate}>미리보기 검증</button>
                  <button type="button" className="btn-primary" disabled=${!draft?.writable || draft.busy} onClick=${editor.save}>저장</button>
                </div>
              `}
            </div>
            ${canEdit && draft && !draft.writable && html`
              <div className="kn-skill-location">
                <strong>읽기 전용</strong>
                <span>출처 <bdi>${draft.skill.identity.source_id}</bdi></span>
                <span>폴더 <bdi>${draft.skill.identity.package_id}</bdi></span>
                ${preferredEntry && skillKey(preferredEntry) !== skillKey(draft.skill) && html`
                  <div className="kn-skill-shadow-note">
                    <span>이름으로 호출할 때는 <bdi>${preferredEntry.identity.source_id}</bdi>의
                      <bdi>${preferredEntry.identity.package_id}</bdi> 폴더가 우선합니다.</span>
                    ${!draft.error && html`<button type="button" className="btn-ghost" disabled=${draft.busy}
                      onClick=${() => {
                        setSearch(preferredEntry.identity.name)
                        void handleOpenSkill(preferredEntry)
                      }}>기본 스킬 열기</button>`}
                  </div>
                `}
              </div>
            `}
            ${!canEdit
              ? html`<div className="dtable-absent" data-testid="skills-admin-locked" role="status">SKILL.md 본문 조회 및 편집은 관리자 전용입니다.</div>`
              : html`
                  ${editor.error && html`<div id=${errId} role="alert" className="ap-error">${editor.error}</div>`}
                  ${draft?.note && html`<div className="mono" role="status">${draft.note}</div>`}
                  ${draft?.history && html`<${SkillHistory} skill=${draft.skill} history=${draft.history} />`}
                  ${draft
                    ? draft.reading
                      ? html`<${MarkdownContent} text=${instructionMarkdown(draft.source)} document />`
                      : html`
                        <textarea
                          aria-label="SKILL.md 원문"
                          aria-describedby=${editor.error ? errId : undefined}
                          rows=${14}
                          readOnly=${!draft.writable}
                          value=${draft.source}
                          onInput=${(e: SyntheticEvent<HTMLTextAreaElement>) => editor.setSource(e.currentTarget.value)}
                          className="mono"
                          style=${{ width: '100%', padding: 'var(--sp-2)', fontSize: 'var(--fs-12)', background: 'var(--bg-0)', border: '1px solid var(--line-1)', borderRadius: 'var(--radius-sm)' }}
                        />
                      `
                    : !selectedSkill ? html`<div className="dtable-absent">목록에서 스킬을 선택하면 SKILL.md 본문을 불러옵니다.</div>`
                    : !editor.error && html`<div role="status">원문을 불러오는 중입니다.</div>`}
                `}
          </div>
        </div>
      `}
    </div>
  `
}
