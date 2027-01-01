/**
 * How the job that picks what a Keeper remembers (`librarian_memory`) stands for each Keeper, the stuck ones first,
 * and what an admin can do about one.
 */

import '../../styles/features/knowledge-prose.css'
import type { ReactNode } from 'react'
import { KeeperBadge } from '../../components/keeper-badge'
import { DataTable, type DataTableColumn } from '../../components/primitives/data-table'
import { authSession, canAccessAdmin, canManageWorkspaceContent } from '../../core/auth'
import { resolveCopy, type BilingualCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { modelJobPath } from '../../routes/paths'
import { jobWords, say } from '../models/words'
import { SettingsLink } from '../settings/settings-link'
import { MemoryActButtons, MemoryActPanel, stopWords, useMemoryActs, type MemoryActTarget } from './memory-acts'
import { writerAlarmWords, writerBacklogs, writerLevels } from './memory-writer-alerts'
import { formatBytes, type LibrarianWriterRow, type LibrarianWriters, type MemoryWriterState } from './types'

const JOB = 'librarian_memory'

export function MemoryJobSection({ job, badges, children }: {
  readonly job: typeof JOB | 'workspace_memory_curator'
  readonly badges?: ReactNode
  readonly children: ReactNode
}) {
  const { name, about } = jobWords(job)
  const session = authSession.value
  return html`
    <section className="kn-section" aria-label=${resolveCopy(name)}>
      <div className="kn-section-head">
        <h2 className="kn-section-title">${resolveCopy(name)}</h2>
        ${badges}
      </div>
      <p className="kn-job-links">
        ${about !== null && html`<span>${resolveCopy(about)}</span>`}
        ${canAccessAdmin(session) && html`<a href=${`#${modelJobPath(job)}`}>${canManageWorkspaceContent(session)
          ? say('이 작업의 모델 바꾸기 →', 'Change the model of this job →')
          : say('이 작업의 모델 보기 →', 'View the model of this job →')}</a>`}
        ${job === JOB && html`<${SettingsLink} page="memory" section="made" />`}
      </p>
      ${children}
    </section>
  `
}

interface StateWords {
  readonly words: BilingualCopy
  readonly tone: 'ok' | 'idle' | 'warn' | 'err'
  /** Where the row stands in the table: what waits for a person is first. */
  readonly rank: number
}

function stateWords(state: MemoryWriterState): StateWords {
  switch (state) {
    case 'stopped': return { words: { ko: '멈춤', en: 'Stopped' }, tone: 'err', rank: 0 }
    case 'refused_at_bottom': return { words: { ko: '모든 모델이 거절함', en: 'Refused by every model' }, tone: 'err', rank: 1 }
    case 'resting': return { words: { ko: '적지 못해 다시 시도할 예정', en: 'Wrote nothing, will try again' }, tone: 'warn', rank: 2 }
    case 'asking': return { words: { ko: '모델에 묻는 중', en: 'Asking a model' }, tone: 'ok', rank: 3 }
    case 'booting': return { words: { ko: '아직 시작하지 않음', en: 'Not started yet' }, tone: 'idle', rank: 4 }
    case 'idle': return { words: { ko: '대기', en: 'Waiting' }, tone: 'ok', rank: 5 }
    case 'retired': return { words: { ko: '끝남', en: 'Ended' }, tone: 'idle', rank: 6 }
  }
}

function State({ row }: { readonly row: LibrarianWriterRow }) {
  const { words, tone } = stateWords(row.state)
  const level = writerLevels[row.level]
  const showBacklog = row.alarms.length > 0 || (row.backlog !== 'CAUGHT_UP' && row.backlog !== 'NO_OPEN_STORE')
  return html`
    <div className="kn-writer-status">
      <span className=${`kn-badge kn-badge--${level.tone ?? tone}`}>${resolveCopy(words)}</span>
      ${level.tone !== null && html`<strong>${resolveCopy(level)}</strong>`}
      ${showBacklog && html`<span>${resolveCopy(writerBacklogs[row.backlog])}</span>`}
    </div>
    ${row.alarms.map(code => html`
      <p className="kn-writer-alarm" key=${code}>
        <code>${code}</code> ${resolveCopy(writerAlarmWords(code, row.backlog, row.hasLane))}
      </p>`)}
    ${row.stopReason !== null && html`<p>${stopWords(row.stopReason)}</p>`}
    ${row.snapshotFault !== null && html`<p>${say('기억 파일', 'Memory file')}: <span className="mono">${row.snapshotFault}</span></p>`}
    ${row.snapshotSha !== null && html`<p>${say('기억 파일', 'Memory file')}: ${formatBytes(row.snapshotBytes)}</p>`}
  `
}

function targetOf(row: LibrarianWriterRow): MemoryActTarget {
  return {
    keeper: row.keeper,
    acts: row.availableActs,
    file: row.snapshotSha === null ? { kind: 'absent' } : { kind: 'present', sha: row.snapshotSha },
  }
}

/** Remounted for each session, so nothing of one is sent or shown in the next. */
export function MemoryJobState({ writers, fresh, onActed }: {
  /** `null` when this server does not run the job. */
  readonly writers: LibrarianWriters | null
  readonly fresh: boolean
  readonly onActed: () => Promise<boolean>
}) {
  const acts = useMemoryActs({ canAct: session => fresh && canManageWorkspaceContent(session), onActed })
  const columns: readonly DataTableColumn<LibrarianWriterRow>[] = [
    {
      id: 'keeper',
      header: 'Keeper',
      sortable: true,
      sortValue: (row) => row.keeper,
      cell: (row) => html`<${KeeperBadge} id=${row.keeper} portrait=${true} />`,
    },
    {
      id: 'state',
      header: say('상태', 'State'),
      sortable: true,
      sortValue: (row) => `${writerLevels[row.level].order}/${stateWords(row.state).rank}`,
      cell: (row) => html`<${State} row=${row} />`,
    },
    ...(acts.mayAct ? [{
      id: 'acts',
      header: say('할 수 있는 일', 'What you can do'),
      cell: (row: LibrarianWriterRow) => html`
        <${MemoryActButtons} acts=${acts} target=${targetOf(row)}
          emptyLabel=${say('복구 작업 없음', 'No recovery available')} />`,
    }] : []),
  ]

  const badges = html`<div className="kn-chips">
    ${writers === null
      ? html`<span className="kn-badge kn-badge--idle">${say('이 서버에서 돌지 않음', 'Not run by this server')}</span>`
      : html`
        ${writers.errorCount > 0 && html`<span className="kn-badge kn-badge--err">${say('오류', 'Errors')} ${writers.errorCount}</span>`}
        ${writers.warnCount > 0 && html`<span className="kn-badge kn-badge--warn">${say('경고', 'Warnings')} ${writers.warnCount}</span>`}
      `}
  </div>`
  return html`
    <${MemoryJobSection} job=${JOB} badges=${badges}>
      <${MemoryActPanel} acts=${acts} />

      ${writers !== null && html`
        <${DataTable}
          data=${writers.keepers}
          columns=${columns}
          getRowId=${(row: LibrarianWriterRow) => row.keeper}
          initialSort=${{ id: 'state' }}
          caption=${resolveCopy(jobWords(JOB).name)}
          emptyLabel=${say('아직 이 작업을 시작한 Keeper가 없습니다.', 'No Keeper has started this job yet.')}
        />
      `}
    <//>
  `
}
