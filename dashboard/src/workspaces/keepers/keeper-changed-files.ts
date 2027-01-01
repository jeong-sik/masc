/**
 * The files a Keeper changed, by the folder it works in. A folder's changes
 * are read when it is opened. Where there is one folder, it starts open.
 * The reads are in keeper-changed-files-api.ts.
 */

import { ChevronDown } from 'lucide-react'
import { useEffect, useState } from 'react'
import { TimeAgo } from '../../components/common/time-ago'
import { resourceCache } from '../../core'
import { html } from '../../lib/html'
import {
  folderChangesKey,
  loadFolderChanges,
  loadWorkFolders,
  workFoldersKey,
  type ChangedFile,
  type ChangedFiles,
  type CommittedChanges,
  type FolderChanges,
  type UncommittedKind,
  type WorkFolder,
  type WorkFolderHead,
  type WorkFolders,
} from './keeper-changed-files-api'
import { gitReadFailureText, sameComparison, type FileComparison } from './keeper-file-history-api'
import './keeper-changed-files.css'

const CHANGE_LABELS: Readonly<Record<UncommittedKind, string>> = {
  added: '추가',
  modified: '수정',
  deleted: '삭제',
  type_changed: '종류 바뀜',
  new: '새 파일',
  unmerged: '충돌',
  repository: '다른 저장소',
}

export interface OpenChange {
  readonly path: string
  readonly comparison: FileComparison
}

type OnOpenChange = (path: string, comparison: FileComparison) => void

/** How a file that is not committed is compared; `null` for a folder git does
 *  not look into. */
function uncommittedComparison(change: UncommittedKind): FileComparison | null {
  switch (change) {
    case 'new':
      return { kind: 'new_file' }
    case 'repository':
      return null
    case 'added':
    case 'modified':
    case 'deleted':
    case 'type_changed':
    case 'unmerged':
      return { kind: 'uncommitted' }
  }
}

const below = (folder: string, path: string): string =>
  folder !== '' && path.startsWith(`${folder}/`) ? path.slice(folder.length + 1) : path

function ChangeRow(props: {
  readonly folder: string
  readonly file: ChangedFile<UncommittedKind>
  readonly comparison: FileComparison | null
  readonly open: OpenChange | null
  readonly onOpen: OnOpenChange
}) {
  const { file, comparison, open } = props
  const row = html`
    <span className="kp-changed-kind" data-change=${file.change}>${CHANGE_LABELS[file.change]}</span>
    <span className="kp-changed-path mono">${below(props.folder, file.path)}</span>
  `
  if (comparison === null) return html`<div className="kp-changed-row">${row}</div>`
  const picked = open !== null && open.path === file.path && sameComparison(open.comparison, comparison)
  return html`
    <button
      type="button"
      className="kp-changed-row"
      aria-pressed=${picked ? 'true' : 'false'}
      data-changed-path=${file.path}
      data-comparison-kind=${comparison.kind}
      onClick=${() => props.onOpen(file.path, comparison)}
    >${row}</button>
  `
}

function ChangeList<K extends UncommittedKind>(props: {
  readonly title: string
  readonly testId: string
  readonly folder: string
  readonly changes: ChangedFiles<K>
  readonly comparisonOf: (change: K) => FileComparison | null
  readonly open: OpenChange | null
  readonly onOpen: OnOpenChange
}) {
  const { files, total, withheld } = props.changes
  return html`
    <section data-testid=${props.testId}>
      <h4 className="kp-changed-title">${props.title} ${total}</h4>
      ${files.map((file) => html`
        <${ChangeRow}
          key=${`${file.change}:${file.path}`}
          folder=${props.folder}
          file=${file}
          comparison=${props.comparisonOf(file.change)}
          open=${props.open}
          onOpen=${props.onOpen}
        />
      `)}
      ${total > files.length && html`<p className="kp-changed-note">${files.length}개까지 보입니다.</p>`}
      ${withheld > 0 && html`<p className="kp-changed-note">이름을 보여 줄 수 없는 파일이 ${withheld}개 더 있습니다.</p>`}
    </section>
  `
}

function Committed(props: {
  readonly folder: string
  readonly committed: CommittedChanges
  readonly open: OpenChange | null
  readonly onOpen: OnOpenChange
}) {
  const { committed } = props
  switch (committed.kind) {
    case 'since_unknown':
      return html`<p className="kp-changed-note" data-testid="files-committed-unknown">
        저장소의 기본 가지를 모르거나 아직 커밋이 없어, 커밋한 파일은 나누지 못했습니다.
      </p>`
    case 'nothing_shared':
      return html`<p className="kp-changed-note" data-testid="files-committed-unknown">
        기본 가지(${committed.defaultBranch})와 함께 가진 커밋이 없어, 커밋한 파일은 나누지 못했습니다.
      </p>`
    case 'fork_not_fetched':
      return html`<p className="kp-changed-note" data-testid="files-committed-unknown">
        최근 커밋만 받은 폴더라 기본 가지(${committed.defaultBranch})와 갈라진 곳을 알 수 없어, 커밋한 파일은 나누지 못했습니다.
      </p>`
    case 'since_fork': {
      const comparison: FileComparison = { kind: 'since_fork', fork: committed.fork }
      return html`<${ChangeList}
        title=${`기본 가지(${committed.defaultBranch})와 갈라진 뒤 커밋함`}
        testId="files-committed"
        folder=${props.folder}
        changes=${committed.changes}
        comparisonOf=${() => comparison}
        open=${props.open}
        onOpen=${props.onOpen}
      />`
    }
  }
}

function FolderChangesView(props: {
  readonly keeper: string
  readonly folder: WorkFolder
  readonly open: OpenChange | null
  readonly onOpen: OnOpenChange
}) {
  const { keeper, folder } = props
  // A scan can change the order and timestamps without changing the checkout.
  const key = folderChangesKey(keeper, folder)
  useEffect(() => {
    void loadFolderChanges(keeper, folder, 'mount')
  }, [key])
  const observed = resourceCache.observe<FolderChanges>(key).value
  switch (observed.kind) {
    case 'loading':
    case 'unreported':
      return html`<p className="kp-changed-note" role="status">바뀐 파일을 읽는 중…</p>`
    case 'absent':
    case 'failed':
      return html`
        <div className="kp-changed-note" data-testid="files-changes-failed">
          <span role="alert">${observed.kind === 'failed'
            ? gitReadFailureText(observed.error)
            : '이 폴더가 없거나 git 저장소가 아닙니다.'}</span>
          <button type="button" className="rich-code-btn"
            onClick=${() => void loadFolderChanges(keeper, folder, 'manual')}>다시</button>
        </div>
      `
    case 'value': {
      const { root, uncommitted, committed } = observed.data
      return html`
        ${observed.stale && html`<p className="kp-changed-note" role="status">이전 조회의 파일 목록입니다.</p>`}
        <${ChangeList}
          title="커밋하지 않음"
          testId="files-uncommitted"
          folder=${root}
          changes=${uncommitted}
          comparisonOf=${uncommittedComparison}
          open=${props.open}
          onOpen=${props.onOpen}
        />
        <${Committed} folder=${root} committed=${committed} open=${props.open} onOpen=${props.onOpen} />
      `
    }
  }
}

function FolderHead({ head }: { readonly head: WorkFolderHead }) {
  switch (head.kind) {
    case 'branch':
      return html`<span className="kp-changed-branch mono">${head.name}</span>`
    case 'detached':
      return html`<span className="kp-changed-headless">가지 없음</span>`
    case 'unread':
      return html`<span className="kp-changed-headless">가지를 읽지 못함</span>`
  }
}

interface FolderGroup {
  /** The folder they are all in; empty for the Keeper's root. */
  readonly parent: string
  readonly folders: readonly WorkFolder[]
}

/** The groups and what is in them keep the order of the folders: the latest worked in first. */
function groupByParent(folders: readonly WorkFolder[]): readonly FolderGroup[] {
  const groups = new Map<string, WorkFolder[]>()
  for (const folder of folders) {
    const parent = folder.path.slice(0, Math.max(0, folder.path.lastIndexOf('/')))
    const group = groups.get(parent)
    if (group === undefined) groups.set(parent, [folder])
    else group.push(folder)
  }
  return [...groups].map(([parent, inside]) => ({ parent, folders: inside }))
}

/** A Keeper's tools keep checkouts in dot folders (`.opam`, `.tmp`), often more
 *  of them than it works in. They go behind one row, unless there is nothing
 *  else, or the root is a checkout and a dot folder can hold its worktrees. */
function splitDotFolders(folders: readonly WorkFolder[]): {
  readonly shown: readonly WorkFolder[]
  readonly dotted: readonly WorkFolder[]
} {
  const shown = folders.filter(({ path }) => !path.startsWith('.'))
  if (shown.length === 0 || shown.some(({ path }) => path === '')) return { shown: folders, dotted: [] }
  return { shown, dotted: folders.filter(({ path }) => path.startsWith('.')) }
}

export function ChangedFilesPanel(props: {
  readonly keeper: string
  readonly open: OpenChange | null
  readonly onOpen: OnOpenChange
}) {
  const { keeper } = props
  // `null` until the folders are first known. A folder found later opens none
  // and closes none.
  const [opened, setOpened] = useState<ReadonlySet<string> | null>(null)
  const [dottedOpen, setDottedOpen] = useState(false)
  useEffect(() => {
    void loadWorkFolders(keeper, 'mount')
  }, [keeper])

  const observed = resourceCache.observe<WorkFolders>(workFoldersKey(keeper)).value
  // The file tree below says that the Keeper's folder is not there.
  if (observed.kind === 'absent') return null

  const folders: readonly WorkFolder[] = observed.kind === 'value' ? observed.data.folders : []
  const { shown, dotted } = splitDotFolders(folders)
  if (opened === null && folders.length > 0) {
    setOpened(new Set(shown.length === 1 ? shown.map(({ path }) => path) : []))
  }
  const isOpen = (path: string): boolean => opened !== null && opened.has(path)
  const toggle = (path: string) => {
    const next = new Set(opened)
    if (!next.delete(path)) next.add(path)
    setOpened(next)
  }
  const reread = () => {
    void loadWorkFolders(keeper, 'manual')
    for (const folder of folders) if (isOpen(folder.path)) void loadFolderChanges(keeper, folder, 'manual')
  }

  const folderRow = ({ path, head, workedAtMs }: WorkFolder) => html`
    <div key=${path} className="kp-changed-folder">
      <button
        type="button"
        className="kp-changed-folder-row"
        aria-expanded=${isOpen(path) ? 'true' : 'false'}
        data-folder=${path}
        title=${path === '' ? undefined : path}
        onClick=${() => toggle(path)}
      >
        <${ChevronDown} className="kp-changed-caret" size=${14} aria-hidden="true" />
        <span className="kp-changed-place">
          <span className="kp-changed-name">${path === '' ? '맨 위 폴더' : path.slice(path.lastIndexOf('/') + 1)}</span>
          <${FolderHead} head=${head} />
        </span>
        ${workedAtMs !== null && html`<${TimeAgo} timestamp=${workedAtMs} what="마지막 Git 작업" class="kp-changed-worked" />`}
      </button>
      ${isOpen(path) && html`
        <div className="kp-changed-inside">
          <${FolderChangesView} keeper=${keeper} folder=${{ path, head, workedAtMs }} open=${props.open} onOpen=${props.onOpen} />
        </div>
      `}
    </div>
  `
  const folderGroups = (listed: readonly WorkFolder[]) => groupByParent(listed).map(({ parent, folders: inside }) => html`
    <div key=${parent} className="kp-changed-group" role="group" aria-label=${parent === '' ? '맨 위 폴더' : parent}>
      ${parent !== '' && html`<p className="kp-changed-parent mono" aria-hidden="true">${parent}/</p>`}
      ${inside.map(folderRow)}
    </div>
  `)

  return html`
    <section className="kp-files-pane kp-changed" aria-label="바뀐 파일">
      <header className="kp-changed-head">
        <h3>바뀐 파일</h3>
        <button type="button" className="rich-code-btn" onClick=${reread}>새로 읽기</button>
      </header>
      ${(observed.kind === 'loading' || observed.kind === 'unreported')
        && html`<p className="kp-changed-note" role="status">작업 폴더를 찾는 중…</p>`}
      ${observed.kind === 'failed' && html`
        <p className="kp-changed-note" role="alert" data-testid="files-folders-failed">
          ${gitReadFailureText(observed.error)}
        </p>
      `}
      ${observed.kind === 'value' && observed.stale && html`
        <p className="kp-changed-note" role="status">이전 조회의 작업 폴더입니다.</p>
      `}
      ${observed.kind === 'value' && !observed.stale && observed.data.complete && folders.length === 0 && html`
        <p className="kp-changed-note" data-testid="files-folders-empty">git 저장소가 없습니다.</p>
      `}
      ${folderGroups(shown)}
      ${dotted.length > 0 && html`
        <div className="kp-changed-dotted">
          <button
            type="button"
            className="kp-changed-folder-row"
            aria-expanded=${dottedOpen ? 'true' : 'false'}
            data-testid="files-dot-folders"
            onClick=${() => setDottedOpen(!dottedOpen)}
          >
            <${ChevronDown} className="kp-changed-caret" size=${14} aria-hidden="true" />
            <span className="kp-changed-headless">점(.)으로 시작하는 폴더 안의 저장소 ${dotted.length}개</span>
          </button>
          ${dottedOpen && folderGroups(dotted)}
        </div>
      `}
      ${observed.kind === 'value' && !observed.data.complete && html`
        <p className="kp-changed-note" data-testid="files-folders-cut">여기 없는 작업 폴더가 더 있을 수 있습니다.</p>
      `}
    </section>
  `
}
