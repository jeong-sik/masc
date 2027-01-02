/**
 * Entity Tab: `Files` (`/keepers/:name/files`)
 *
 * What the Keeper changed and its tree on the left, the open file in the
 * middle, its commits and its outline on the right. A changed file or a commit
 * shows what changed in the file's place.
 * A row of the file picks a line; the names on that line can be asked about
 * (definition, hover, references) of the Keeper's language server. A
 * definition or reference inside the tree opens there.
 *
 * The language server is asked only when the operator asks: the outline
 * when its button is pressed, a name when a question is pressed. Each
 * question starts a server in the Keeper's sandbox and holds the endpoint
 * while it runs, so opening files does not ask, and a file no server covers
 * is not asked about at all.
 *
 * Reads: see keeper-files-api.ts, keeper-changed-files-api.ts,
 * keeper-file-history-api.ts and keeper-code-outline.ts. The server reads the tree, a file and its commits
 * for an Admin and for the owner of a person's Keeper, and tells anybody else
 * that there is none; the language server's questions are the operator's.
 */

import { html } from '../../lib/html'
import { Suspense, useCallback, useEffect, useId, useMemo, useRef, useState, type FormEvent, type MouseEvent as ReactMouseEvent } from 'react'
import { ErrorBoundary } from '../../components/common/error-boundary'
import { HighlightedCodeBlock, type CodeLineSelection } from '../../components/common/rich-code-preview'
import { languageTagOfPath } from '../../components/common/source-payload'
import type { DiffLineSelection } from '../../components/common/unified-diff'
import { authSession, canAccessAdmin, currentSessionEpoch, resourceCache, sessionEpoch, type Observed } from '../../core'
import {
  appendMemoSteerDraft,
  extractDiffIdeMemos,
  extractIdeMemos,
  formatCodeLineSteerDraft,
  formatDiffLineSteerDraft,
  formatMemoSteerDraft,
  indexDiffIdeMemos,
  indexLineIdeMemos,
  type DiffAnchor,
  type DiffIdeMemo,
  type IdeMemo,
} from '../../lib/ide-memo'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { sharedStoragePath } from '../../routes/paths'
import { currentRoute, keeperTabAddress, navigate } from '../../routes/router'
import {
  accessLabel,
  identityWarning,
  loadSharedStorageEntries,
  loadSharedStorageFile,
  sharedStorageEntriesKey,
  sharedStorageFileKey,
  storageNotice,
  useKeeperSharedStorageSummary,
  type SharedStorageDirectoryListing,
  type SharedStorageFileRead,
  type SharedStorageSummary,
} from '../shared-storage'
import { OutlinePanel, loadOutline, outlineKey, type OutlineSymbol } from './keeper-code-outline'
import { ChangedFilesPanel } from './keeper-changed-files'
import { keeperChatDraft, keeperChatDraftScope, typeMessage } from './keeper-chat-draft'
import { FileChangeView, FileHistoryPanel } from './keeper-file-history'
import {
  changeKey,
  historyKey,
  loadFileChange,
  loadFileHistory,
  newFileChange,
  type FileChange,
  type FileCommit,
  type FileComparison,
} from './keeper-file-history-api'
import { isPersonKeeperOwner } from './keeper-access'
import {
  FILE_ABSENT_TEXT,
  TREE_ABSENT_TEXT,
  TREE_NOT_YOURS_TEXT,
  answerFailureText,
  answerKey,
  fileFailureText,
  fileKey,
  languageServerCovers,
  levelKey,
  loadFile,
  loadLevel,
  loadNameAnswer,
  namesOnLine,
  noLanguageServerText,
  treeFailureText,
  type FilesFileRead,
  type FilesTreeNode,
  type LineName,
  type NameAnswer,
  type NameAsk,
  type NameQuestion,
} from './keeper-files-api'
import { readKeeperRosterSources } from './keeper-roster-read'
import type { KeeperSymbolGrepDrawerProps } from './keeper-symbol-grep-drawer'
import './keeper-code-outline.css'
import './keeper-files.css'

const symbolGrepDrawer = createPreloadableLazy<KeeperSymbolGrepDrawerProps>(
  async () => (await import('./keeper-symbol-grep-drawer')).KeeperSymbolGrepDrawer,
)

export interface KeeperFilesTabProps {
  readonly keeperName: string
}

export function KeeperFilesTab(props: KeeperFilesTabProps) {
  return html`<${KeeperFilesView} key=${JSON.stringify([sessionEpoch.value, props.keeperName])} ...${props} />`
}

const QUESTIONS: readonly { readonly question: NameQuestion; readonly label: string }[] = [
  { question: 'definition', label: '정의' },
  { question: 'hover', label: '설명' },
  { question: 'references', label: '참조' },
]

/** The file's lines as the code block numbers its rows. */
export function fileLines(content: string): readonly string[] {
  return content.replace(/\r\n/g, '\n').split('\n')
}

/** Whether the roster says that the Keeper is somebody else's, so that a 404 is the server's refusal and reading again
 *  brings the same. */
function filesAreSomebodyElses(keeperName: string): boolean {
  const session = authSession.value
  const { roster } = readKeeperRosterSources()
  const row = roster.kind === 'value' ? roster.data.rows.find((keeper) => keeper.name === keeperName) : undefined
  const ownership = row?.ownership
  if (ownership === undefined || ownership.kind === 'unknown') return false
  return !canAccessAdmin(session) && !isPersonKeeperOwner(ownership, session)
}

/** What a comparison found. A new file is compared with nothing, so its
 *  contents are the answer and git is not asked. */
function observedChange(
  keeper: string,
  path: string,
  comparison: FileComparison,
  file: Observed<FilesFileRead>,
): Observed<FileChange> {
  if (comparison.kind !== 'new_file') {
    return resourceCache.observe<FileChange>(changeKey(keeper, path, comparison)).value
  }
  return file.kind === 'value' ? { ...file, data: newFileChange(file.data.content, file.data.revision) } : file
}

function TreeLevel(props: {
  readonly keeper: string
  readonly dir: string
  readonly depth: number
  readonly expanded: ReadonlySet<string>
  readonly openPath: string | null
  readonly onToggle: (path: string) => void
  readonly onOpen: (path: string) => void
}) {
  const observed = resourceCache.observe<readonly FilesTreeNode[]>(levelKey(props.keeper, props.dir)).value
  const retry = () => void loadLevel(props.keeper, props.dir, 'manual')
  switch (observed.kind) {
    case 'loading':
      return html`<p className="kp-files-note" role="status">읽는 중…</p>`
    case 'absent':
      // A 404: the Keeper's workspace is not there (a missing directory
      // under it answers an empty level instead), or not for this person.
      if (filesAreSomebodyElses(props.keeper)) {
        return html`<p className="kp-files-note" data-testid="files-tree-not-yours">${TREE_NOT_YOURS_TEXT}</p>`
      }
      return html`
        <div className="kp-files-note" data-testid="files-tree-absent">
          <span role="alert">${TREE_ABSENT_TEXT}</span>
          <button type="button" className="rich-code-btn" onClick=${retry}>다시</button>
        </div>
      `
    case 'unreported':
      return html`
        <p className="kp-files-note">
          ${observed.reason ?? '아직 읽지 않았습니다.'}
          <button type="button" className="rich-code-btn" onClick=${retry}>읽기</button>
        </p>
      `
    case 'failed':
      return html`
        <div className="kp-files-note" data-testid="files-tree-failed">
          <span role="alert">${treeFailureText(observed.error)}</span>
          <button type="button" className="rich-code-btn" onClick=${retry}>다시</button>
        </div>
      `
    case 'value':
      if (observed.data.length === 0) {
        return html`<p className="kp-files-note" data-testid="files-tree-empty">${props.depth === 0 ? '파일이 없습니다.' : '비어 있습니다.'}</p>`
      }
      return html`
        <ul className="kp-files-tree" role=${props.depth === 0 ? 'tree' : 'group'}>
          ${observed.data.map((node) => {
            const open = props.expanded.has(node.path)
            return html`
              <li key=${node.path} role="treeitem" aria-expanded=${node.hasChildren ? String(open) : undefined}>
                <button
                  type="button"
                  className=${`kp-files-node${node.path === props.openPath ? ' is-open' : ''}`}
                  style=${{ '--files-depth': props.depth }}
                  data-path=${node.path}
                  onClick=${() => (node.hasChildren ? props.onToggle(node.path) : props.onOpen(node.path))}
                >
                  <span className="kp-files-caret" aria-hidden="true">${node.hasChildren ? (open ? '▾' : '▸') : ''}</span>
                  <span className="kp-files-label" title=${node.label}>${node.label}</span>
                </button>
                ${node.hasChildren && open && html`
                  <${TreeLevel} ...${props} dir=${node.path} depth=${props.depth + 1} />
                `}
              </li>
            `
          })}
        </ul>
      `
  }
}

function AnswerPanel(props: {
  readonly observed: Observed<NameAnswer>
  readonly onOpenLocation: (path: string, line: number) => void
  readonly onRetry: () => void
}) {
  const { observed } = props
  switch (observed.kind) {
    case 'loading':
      return html`<p className="kp-files-note" role="status">언어 서버에 묻는 중…</p>`
    case 'absent':
    case 'unreported':
      return html`<p className="kp-files-note">${observed.reason ?? '답이 없습니다.'}</p>`
    case 'failed':
      return html`
        <div className="kp-files-note" data-testid="files-answer-failed">
          <span role="alert">${answerFailureText(observed.error)}</span>
          <button type="button" className="rich-code-btn" onClick=${props.onRetry}>다시</button>
        </div>
      `
    case 'value': {
      const answer = observed.data
      if (answer.kind === 'hover') {
        return answer.text === null
          ? html`<p className="kp-files-note" data-testid="files-answer-empty">이 자리에 대해 언어 서버가 할 말이 없습니다.</p>`
          : html`<pre className="kp-files-hover mono" data-testid="files-answer-hover">${answer.text}</pre>`
      }
      if (answer.locations.length === 0) {
        return html`<p className="kp-files-note" data-testid="files-answer-empty">찾은 곳이 없습니다.</p>`
      }
      return html`
        <ol className="kp-files-locations mono" data-testid="files-answer-locations">
          ${answer.locations.map((location, index) => html`
            <li key=${index}>
              ${location.inWorkspace
                ? html`<button
                    type="button"
                    className="kp-files-location"
                    onClick=${() => props.onOpenLocation(location.path, location.line)}
                  >${location.path}:${location.line}</button>`
                : html`<span className="kp-files-location is-outside" title="Keeper 트리 밖">${location.path}:${location.line}</span>`}
            </li>
          `)}
        </ol>
      `
    }
  }
}

type OpenFileTarget =
  | { readonly kind: 'sandbox'; readonly path: string }
  | {
      readonly kind: 'shared'
      readonly storage: string
      readonly directory: readonly string[]
      readonly name: string
    }

function sharedDirKey(storage: string, directory: readonly string[]): string {
  return JSON.stringify([storage, ...directory])
}

function sharedFileId(storage: string, directory: readonly string[], name: string): string {
  return JSON.stringify([storage, ...directory, name])
}

function sharedDisplayPath(storage: string, directory: readonly string[], name: string): string {
  return [storage, ...directory, name].join('/')
}

function formatByteSize(bytes: number): string {
  if (bytes < 1024) return `${bytes} B`
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`
}

function SharedStorageLevel(props: {
  readonly keeperName: string
  readonly storage: string
  readonly directory: readonly string[]
  readonly depth: number
  readonly expandedShared: ReadonlySet<string>
  readonly openSharedId: string | null
  readonly onToggleSharedDir: (storage: string, directory: readonly string[]) => void
  readonly onOpenSharedFile: (storage: string, directory: readonly string[], name: string) => void
}) {
  const observed = resourceCache.observe<SharedStorageDirectoryListing>(
    sharedStorageEntriesKey(props.keeperName, props.storage, props.directory),
  ).value
  const retry = () => void loadSharedStorageEntries(props.keeperName, props.storage, props.directory, 'manual')
  switch (observed.kind) {
    case 'loading':
      return html`<p className="kp-files-note kp-shared-note" role="status">읽는 중…</p>`
    case 'absent':
    case 'unreported':
      return html`
        <p className="kp-files-note kp-shared-note">
          ${observed.reason ?? '목록을 아직 읽지 않았습니다.'}
          <button type="button" className="rich-code-btn" onClick=${retry}>읽기</button>
        </p>
      `
    case 'failed':
      return html`
        <div className="kp-files-note kp-shared-note" data-testid="shared-tree-failed">
          <span role="alert">${observed.error.message}</span>
          <button type="button" className="rich-code-btn" onClick=${retry}>다시</button>
        </div>
      `
    case 'value': {
      const { directories, files, unavailable } = observed.data
      if (directories.length === 0 && files.length === 0) {
        return html`
          <p className="kp-files-note kp-shared-note" data-testid="shared-tree-empty">
            ${unavailable.length > 0 ? `읽을 수 없는 항목 ${unavailable.length}개` : '비어 있습니다.'}
          </p>
        `
      }
      return html`
        <ul className="kp-files-tree" role="group">
          ${directories.map(dirName => {
            const nextDir = [...props.directory, dirName]
            const key = sharedDirKey(props.storage, nextDir)
            const open = props.expandedShared.has(key)
            return html`
              <li key=${`d:${dirName}`} role="treeitem" aria-expanded=${String(open)}>
                <button
                  type="button"
                  className="kp-files-node"
                  style=${{ '--files-depth': props.depth }}
                  data-shared-dir=${[props.storage, ...nextDir].join('/')}
                  onClick=${() => props.onToggleSharedDir(props.storage, nextDir)}
                >
                  <span className="kp-files-caret" aria-hidden="true">${open ? '▾' : '▸'}</span>
                  <span className="kp-files-label" title=${dirName}>${dirName}</span>
                </button>
                ${open && html`
                  <${SharedStorageLevel}
                    ...${props}
                    directory=${nextDir}
                    depth=${props.depth + 1}
                  />
                `}
              </li>
            `
          })}
          ${files.map(entry => {
            const id = sharedFileId(props.storage, props.directory, entry.name)
            return html`
              <li key=${`f:${entry.name}`} role="treeitem">
                <button
                  type="button"
                  className=${`kp-files-node kp-shared-file-node${id === props.openSharedId ? ' is-open' : ''}`}
                  style=${{ '--files-depth': props.depth }}
                  data-shared-file=${sharedDisplayPath(props.storage, props.directory, entry.name)}
                  onClick=${() => props.onOpenSharedFile(props.storage, props.directory, entry.name)}
                >
                  <span className="kp-files-caret" aria-hidden="true"></span>
                  <span className="kp-files-label" title=${entry.name}>${entry.name}</span>
                  <span className="kp-shared-meta mono">${formatByteSize(entry.bytes)}</span>
                </button>
              </li>
            `
          })}
          ${unavailable.length > 0 && html`
            <li className="kp-files-note kp-shared-note">읽을 수 없는 항목 ${unavailable.length}개</li>
          `}
        </ul>
      `
    }
  }
}

function KeeperSharedFolders(props: {
  readonly keeperName: string
  readonly inventory: Observed<SharedStorageSummary>
  readonly expandedShared: ReadonlySet<string>
  readonly openSharedId: string | null
  readonly onToggleSharedDir: (storage: string, directory: readonly string[]) => void
  readonly onOpenSharedFile: (storage: string, directory: readonly string[], name: string) => void
}) {
  const { keeperName, inventory } = props
  const notice = storageNotice(inventory)
  const folders = inventory.kind === 'value' ? inventory.data.sharedStorage.flatMap(folder => {
    const grant = folder.grants.find(g => g.keeperName === keeperName)
    if (!grant) return []
    const unverifiedLabel = folder.backend === 'S3' ? '키 확인 필요' : '경로 확인 필요'
    const warning = identityWarning(grant) ?? (folder.directoryVerified ? null : unverifiedLabel)
    return [{ folder, grant, warning }]
  }) : []
  return html`
    <section className="kp-shared-folders" aria-label="할당된 공유 폴더">
      <div className="kp-shared-head">
        <a href=${`#${sharedStoragePath(keeperName)}`}>공유 폴더</a>
      </div>
      ${notice && html`<div role="status" className="kp-shared-status">${notice}</div>`}
      ${folders.length > 0
        ? html`
            <ul className="kp-files-tree" role="tree">
              ${folders.map(({ folder, grant, warning }) => {
                if (warning !== null) {
                  return html`
                    <li key=${folder.name} className="kp-shared-warning">
                      ${folder.name} · ${warning}
                    </li>
                  `
                }
                const rootKey = sharedDirKey(folder.name, [])
                const open = props.expandedShared.has(rootKey)
                return html`
                  <li key=${folder.name} role="treeitem" aria-expanded=${String(open)}>
                    <button
                      type="button"
                      className="kp-files-node kp-shared-root-node"
                      style=${{ '--files-depth': 0 }}
                      data-shared-root=${folder.name}
                      onClick=${() => props.onToggleSharedDir(folder.name, [])}
                    >
                      <span className="kp-files-caret" aria-hidden="true">${open ? '▾' : '▸'}</span>
                      <span className="kp-files-label" title=${folder.name}>${folder.name}</span>
                      <span className="kp-shared-meta">
                        ${folder.backend === 'S3' ? 'S3 · ' : ''}${accessLabel(grant)}
                      </span>
                    </button>
                    ${open && html`
                      <${SharedStorageLevel}
                        keeperName=${keeperName}
                        storage=${folder.name}
                        directory=${[]}
                        depth=${1}
                        expandedShared=${props.expandedShared}
                        openSharedId=${props.openSharedId}
                        onToggleSharedDir=${props.onToggleSharedDir}
                        onOpenSharedFile=${props.onOpenSharedFile}
                      />
                    `}
                  </li>
                `
              })}
            </ul>
          `
        : !notice && html`<div className="kp-shared-status">등록된 공유 폴더가 없습니다.</div>`}
    </section>
  `
}

function KeeperFilesView({ keeperName }: KeeperFilesTabProps) {
  const isOperator = canAccessAdmin(authSession.value)
  const sharedInventory = useKeeperSharedStorageSummary()
  const [expanded, setExpanded] = useState<ReadonlySet<string>>(() => new Set())
  const [expandedShared, setExpandedShared] = useState<ReadonlySet<string>>(() => new Set())
  const [openTarget, setOpenTarget] = useState<OpenFileTarget | null>(null)
  const [cursorLine, setCursorLine] = useState<number | null>(null)
  const [lineDraft, setLineDraft] = useState('')
  const [pickedName, setPickedName] = useState<LineName | null>(null)
  const [ask, setAsk] = useState<NameAsk | null>(null)
  const lineInputId = useId()
  // What is shown in place of the open file, `null` for the file itself.
  const [comparison, setComparison] = useState<FileComparison | null>(null)
  const filePane = useRef<HTMLElement | null>(null)
  // The file whose outline the operator asked for; another file shows the
  // button again.
  const [outlineAskedFor, setOutlineAskedFor] = useState<string | null>(null)
  const [searchOpen, setSearchOpen] = useState(false)
  const searchToggleRef = useRef<HTMLButtonElement>(null)
  const [draftAdded, setDraftAdded] = useState<{ readonly label: string; readonly seq: number } | null>(null)

  const closeSearchDrawer = useCallback(() => {
    setSearchOpen(false)
    const trigger = searchToggleRef.current
    if (trigger?.isConnected) trigger.focus({ preventScroll: true })
  }, [])

  // The cache is the system kept in step with; it dedupes and keeps the TTL.
  useEffect(() => {
    void loadLevel(keeperName, '', 'mount')
  }, [keeperName])

  const pickLine = (line: number | null) => {
    setCursorLine(line)
    setLineDraft(line === null ? '' : String(line))
    setPickedName(null)
    setAsk(null)
  }

  const readFile = (path: string, reason: 'mount' | 'manual') => {
    void loadFile(keeperName, path, reason)
    void loadFileHistory(keeperName, path, reason)
  }

  const openFile = (path: string, line: number | null) => {
    setOpenTarget({ kind: 'sandbox', path })
    setComparison(null)
    pickLine(line)
    readFile(path, 'mount')
  }

  const readChange = (path: string, asked: FileComparison, reason: 'mount' | 'manual') => {
    if (asked.kind === 'new_file') void loadFile(keeperName, path, reason)
    else void loadFileChange(keeperName, path, asked, reason)
  }

  const compare = (path: string, next: FileComparison) => {
    // A new object, so that picking the same one again moves the page again.
    setComparison({ ...next })
    readChange(path, next, 'mount')
  }

  const openChange = (path: string, next: FileComparison) => {
    openFile(path, null)
    compare(path, next)
  }

  // The button that asks for this goes away with the comparison, so the pane
  // takes the keyboard focus it had.
  const showFile = () => {
    setComparison(null)
    filePane.current?.focus({ preventScroll: true })
  }

  const pickOutlineLine = (line: number) => {
    setComparison(null)
    pickLine(line)
  }

  const rereadHistory = (path: string) => {
    void loadFileHistory(keeperName, path, 'manual')
    if (comparison !== null) readChange(path, comparison, 'manual')
  }

  const openSharedFile = (storage: string, directory: readonly string[], name: string) => {
    setOpenTarget({ kind: 'shared', storage, directory, name })
    setComparison(null)
    pickLine(null)
    void loadSharedStorageFile(keeperName, storage, directory, name, 'mount')
  }

  const askOutline = (path: string) => {
    setOutlineAskedFor(path)
    void loadOutline(keeperName, path, 'mount')
  }

  const toggleDir = (path: string) => {
    const next = new Set(expanded)
    if (next.has(path)) {
      next.delete(path)
    } else {
      next.add(path)
      void loadLevel(keeperName, path, 'mount')
    }
    setExpanded(next)
  }

  const toggleSharedDir = (storage: string, directory: readonly string[]) => {
    const key = sharedDirKey(storage, directory)
    const next = new Set(expandedShared)
    if (next.has(key)) {
      next.delete(key)
    } else {
      next.add(key)
      void loadSharedStorageEntries(keeperName, storage, directory, 'mount')
    }
    setExpandedShared(next)
  }

  const verifiedSharedNames = new Set(
    sharedInventory.kind === 'value'
      ? sharedInventory.data.sharedStorage.flatMap(folder => {
          const grant = folder.grants.find(g => g.keeperName === keeperName)
          if (!grant || !folder.directoryVerified || identityWarning(grant) !== null) return []
          return [folder.name]
        })
      : [],
  )
  const openPath = openTarget?.kind === 'sandbox' ? openTarget.path : null
  const openShared = isOperator && openTarget?.kind === 'shared' ? openTarget : null
  const openSharedRevoked =
    openShared !== null
    && sharedInventory.kind === 'value'
    && !verifiedSharedNames.has(openShared.storage)
  const openSharedId =
    openShared && !openSharedRevoked
      ? sharedFileId(openShared.storage, openShared.directory, openShared.name)
      : null

  const askName = (question: NameQuestion) => {
    if (openPath === null || cursorLine === null || pickedName === null) return
    const next: NameAsk = { keeper: keeperName, path: openPath, line: cursorLine, name: pickedName, question }
    setAsk(next)
    void loadNameAnswer(next, 'mount')
  }

  const file: Observed<FilesFileRead> | null =
    openPath === null ? null : resourceCache.observe<FilesFileRead>(fileKey(keeperName, openPath)).value
  const sharedFile: Observed<SharedStorageFileRead> | null =
    openShared === null
      ? null
      : resourceCache.observe<SharedStorageFileRead>(
          sharedStorageFileKey(keeperName, openShared.storage, openShared.directory, openShared.name),
        ).value
  const change =
    openPath !== null && comparison !== null && file !== null
      ? { path: openPath, comparison, observed: observedChange(keeperName, openPath, comparison, file) }
      : null
  const readingChange = change !== null && change.observed.kind === 'loading'
  // On a narrow screen the file pane is above or below what was clicked. The
  // page moves to it once: while reading it has the room its change will take.
  // From below, a pane taller than the page would show its end, so its heading
  // is brought into view after it. That moves nothing when it already shows.
  useEffect(() => {
    if (comparison === null || filePane.current === null) return
    filePane.current.scrollTop = 0
    filePane.current.scrollIntoView?.({ block: 'nearest' })
    filePane.current.firstElementChild?.scrollIntoView?.({ block: 'nearest' })
  }, [comparison])
  const lines = file?.kind === 'value' ? fileLines(file.data.content) : null
  const cursorText = lines !== null && cursorLine !== null ? lines[cursorLine - 1] ?? null : null
  const names = cursorText === null ? [] : namesOnLine(cursorText)
  const covered = openPath !== null && languageServerCovers(openPath)
  const diffText =
    change?.observed.kind === 'value' && change.observed.data.kind === 'lines'
      ? change.observed.data.diffText
      : null
  const diffMemos = useMemo(() => {
    if (diffText === null) return undefined
    const extracted = extractDiffIdeMemos(diffText)
    return extracted.length > 0 ? indexDiffIdeMemos(extracted) : undefined
  }, [diffText])
  const fileContent = file?.kind === 'value' ? file.data.content : null
  const fileMemos = useMemo(() => {
    if (fileContent === null) return undefined
    const extracted = extractIdeMemos(fileContent)
    return extracted.length > 0 ? indexLineIdeMemos(extracted) : undefined
  }, [fileContent])

  const { roster } = readKeeperRosterSources()
  const keeperRow = roster.kind === 'value'
    ? roster.data.rows.find((keeper) => keeper.name === keeperName) ?? null
    : null
  const canSteerMemo = keeperChatDraftScope(keeperRow, authSession.value, sessionEpoch.value) !== null
  const steerReadOnlyNotice = canSteerMemo || roster.kind === 'loading'
    ? null
    : authSession.value.kind !== 'signed_in'
      ? '로그인 후 코드 줄 메모를 채팅 초안에 담을 수 있습니다.'
      : keeperRow !== null
        ? '이 Keeper의 채팅 입력 권한이 없어 코드 줄 메모는 읽기 전용으로 표시합니다.'
        : 'Keeper 채팅 권한을 확인할 수 없어 코드 줄 메모는 읽기 전용으로 표시합니다.'

  const appendSnippetToChatDraft = useCallback(
    (snippet: string, label: string) => {
      if (snippet.trim().length === 0) return
      const scope = keeperChatDraftScope(keeperRow, authSession.peek(), currentSessionEpoch())
      if (scope === null) return
      const draft = keeperChatDraft(scope)
      typeMessage(draft, appendMemoSteerDraft(draft.text.peek(), snippet))
      draft.focusOnOpen = true
      setDraftAdded((cur) => ({ label, seq: (cur?.seq ?? 0) + 1 }))
    },
    [keeperRow],
  )

  const steerWithMemo = useCallback(
    (path: string, line: number | null, memo: IdeMemo) => {
      const label = line != null && line > 0 ? `${path}:${line}` : path
      appendSnippetToChatDraft(formatMemoSteerDraft({ path, line, memo }), label)
    },
    [appendSnippetToChatDraft],
  )

  const steerWithCodeLines = useCallback(
    (path: string, selectedLines: readonly CodeLineSelection[], revision: string | null) => {
      if (selectedLines.length === 0) return
      const label = selectedLines.length === 1
        ? `${path}:${selectedLines[0]!.line}`
        : `${path} ${selectedLines.length}줄`
      appendSnippetToChatDraft(
        formatCodeLineSteerDraft(
          selectedLines.map((entry) => ({ path, line: entry.line, text: entry.text, revision })),
        ),
        label,
      )
    },
    [appendSnippetToChatDraft],
  )

  const steerWithDiffLines = useCallback(
    (path: string, selections: readonly DiffLineSelection[], anchor: DiffAnchor) => {
      if (selections.length === 0) return
      const first = selections[0]!
      const firstLine = first.newLine ?? first.oldLine
      const label = selections.length === 1
        ? firstLine !== null ? `${path}:${firstLine}` : path
        : `${path} 변경 ${selections.length}줄`
      appendSnippetToChatDraft(
        formatDiffLineSteerDraft(
          selections.map((entry) => ({
            path,
            diffKind: entry.diffKind,
            oldLine: entry.oldLine,
            newLine: entry.newLine,
            text: entry.text,
            anchor,
          })),
        ),
        label,
      )
    },
    [appendSnippetToChatDraft],
  )

  // A click on a row of the code block picks its line; the block numbers
  // rows from 1 and marks the picked one.
  const onCodeClick = (event: ReactMouseEvent) => {
    const target = event.target
    if (!(target instanceof Element)) return
    const row = target.closest('[data-row]')
    const index = row === null ? Number.NaN : Number(row.getAttribute('data-row'))
    if (Number.isInteger(index)) pickLine(index + 1)
  }

  const onLineJumpSubmit = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (lines === null || lines.length === 0) return
    const parsed = Number.parseInt(lineDraft.trim(), 10)
    if (!Number.isInteger(parsed)) return
    pickLine(Math.min(lines.length, Math.max(1, parsed)))
  }

  return html`
    <div className="kp-scroll-pane kp-files" data-keeper-tab="files">
      ${draftAdded !== null && canSteerMemo && html`
        <div className="kp-files-sticky-bar" data-testid="files-draft-sticky-bar">
          <div className="kp-files-draft-confirm" role="status" data-testid="files-draft-added-notice">
            <span>채팅 초안에 담았습니다 · <strong className="mono">${draftAdded.label}</strong></span>
            <div className="kp-files-draft-confirm-actions">
              <button
                type="button"
                className="rich-code-btn is-primary"
                data-testid="files-draft-go-chat"
                onClick=${() => navigate(keeperTabAddress(keeperName, currentRoute.peek().query, 'chat'))}
              >채팅으로 이동</button>
              <button
                type="button"
                className="rich-code-btn"
                data-testid="files-draft-dismiss"
                onClick=${() => setDraftAdded(null)}
              >닫기</button>
            </div>
          </div>
        </div>
      `}
      ${searchOpen && html`
        <div className="kp-files-drawer-slot" data-testid="files-symbol-grep-slot">
          <${ErrorBoundary}
            label="심볼 · 검색"
            severity="recoverable"
            resetKey=${keeperName}
            fallback=${(_error: Error, reset: () => void) => html`
              <div className="kp-files-note" role="alert">
                <span>심볼 · 검색 드로어를 불러오지 못했습니다.</span>
                <button type="button" className="rich-code-btn" onClick=${reset}>다시 시도</button>
              </div>
            `}
          >
            <${Suspense} fallback=${html`<p className="kp-files-note" role="status">심볼 · 검색 불러오는 중…</p>`}>
              <${symbolGrepDrawer.Component}
                keeperName=${keeperName}
                currentPath=${openPath}
                initialQuery=${pickedName?.name ?? null}
                onOpenLocation=${(path: string, line: number) => openFile(path, line)}
                onClose=${closeSearchDrawer}
              />
            <//>
          <//>
        </div>
      `}
      <div className="kp-files-left">
        <div className="kp-files-left-tools">
          <button
            ref=${searchToggleRef}
            type="button"
            className=${`rich-code-btn kp-files-search-toggle${searchOpen ? ' is-active' : ''}`}
            aria-expanded=${searchOpen ? 'true' : 'false'}
            data-testid="files-symbol-grep-toggle"
            onPointerEnter=${() => void symbolGrepDrawer.preload()}
            onFocus=${() => void symbolGrepDrawer.preload()}
            onClick=${() => setSearchOpen((value) => !value)}
          >심볼 · 검색</button>
        </div>
        <${ChangedFilesPanel}
          keeper=${keeperName}
          open=${openPath !== null && comparison !== null ? { path: openPath, comparison } : null}
          onOpen=${openChange}
        />
        <nav className="kp-files-pane kp-files-tree-pane" aria-label="Keeper 파일 트리">
          ${isOperator && html`
            <${KeeperSharedFolders}
              keeperName=${keeperName}
              inventory=${sharedInventory}
              expandedShared=${expandedShared}
              openSharedId=${openSharedId}
              onToggleSharedDir=${toggleSharedDir}
              onOpenSharedFile=${openSharedFile}
            />
          `}
          <${TreeLevel}
            keeper=${keeperName}
            dir=""
            depth=${0}
            expanded=${expanded}
            openPath=${openPath}
            onToggle=${toggleDir}
            onOpen=${(path: string) => openFile(path, null)}
          />
        </nav>
      </div>

      <section
        ref=${filePane}
        tabIndex=${-1}
        className="kp-files-pane kp-files-file-pane"
        aria-label="열린 파일"
        data-reading-change=${readingChange ? 'true' : undefined}
      >
        ${openTarget === null || (openTarget.kind === 'shared' && !isOperator)
          ? html`<p className="kp-files-note">왼쪽에서 파일을 고르세요.</p>`
          : openShared !== null && openSharedRevoked
            ? html`
                <header className="kp-files-file-head kp-shared-file-head mono" data-testid="files-open-path">
                  <span>${sharedDisplayPath(openShared.storage, openShared.directory, openShared.name)}</span>
                  <span className="kp-pill">공유 폴더</span>
                </header>
                <div className="kp-files-note" role="alert" data-testid="files-shared-revoked">
                  이 공유 폴더의 접근 권한이 회수되었거나 확인되지 않습니다.
                </div>
              `
          : openShared !== null && sharedFile !== null
            ? html`
                <header className="kp-files-file-head kp-shared-file-head mono" data-testid="files-open-path">
                  <span>${sharedDisplayPath(openShared.storage, openShared.directory, openShared.name)}</span>
                  <span className="kp-pill">공유 폴더</span>
                </header>
                ${sharedFile.kind === 'loading' && html`<p className="kp-files-note" role="status">읽는 중…</p>`}
                ${sharedFile.kind === 'failed' && html`
                  <div className="kp-files-note" data-testid="files-file-failed">
                    <span role="alert">${sharedFile.error.message}</span>
                    <button
                      type="button"
                      className="rich-code-btn"
                      onClick=${() => void loadSharedStorageFile(keeperName, openShared.storage, openShared.directory, openShared.name, 'manual')}
                    >다시</button>
                  </div>
                `}
                ${(sharedFile.kind === 'absent' || sharedFile.kind === 'unreported') && html`
                  <div className="kp-files-note" role="status">
                    <span>${sharedFile.reason ?? '읽지 못했습니다.'}</span>
                    <button
                      type="button"
                      className="rich-code-btn"
                      onClick=${() => void loadSharedStorageFile(keeperName, openShared.storage, openShared.directory, openShared.name, 'manual')}
                    >다시</button>
                  </div>
                `}
                ${sharedFile.kind === 'value' && (sharedFile.data.binary || sharedFile.data.content == null
                  ? html`
                      <div className="kp-files-note kp-shared-binary" data-testid="files-shared-binary">
                        <span>바이너리 파일은 인라인 미리보기를 지원하지 않습니다.</span>
                        <span className="mono">${formatByteSize(sharedFile.data.bytes)} · sha256 ${sharedFile.data.sha256.slice(0, 12)}</span>
                      </div>
                    `
                  : html`
                      <div className="kp-files-code" data-testid="files-code">
                        <${HighlightedCodeBlock}
                          source=${sharedFile.data.content}
                          rawLang=${languageTagOfPath(sharedFile.data.name) ?? ''}
                          scopeKey=${`shared:${openSharedId ?? sharedDisplayPath(openShared.storage, openShared.directory, openShared.name)}`}
                          firstLine=${1}
                          highlightLine=${null}
                          fold=${false}
                        />
                      </div>
                    `)}
              `
            : file === null
              ? html`<p className="kp-files-note">왼쪽에서 파일을 고르세요.</p>`
              : change !== null
              ? html`
              <header className="kp-files-file-head kp-shared-file-head">
                <span className="mono" data-testid="files-open-path">${change.path}</span>
                <button type="button" className="rich-code-btn" onClick=${showFile}>지금 내용 보기</button>
              </header>
              <${FileChangeView}
                observed=${change.observed}
                path=${change.path}
                comparison=${change.comparison}
                onRetry=${() => readChange(change.path, change.comparison, 'manual')}
                ideMemos=${diffMemos}
                onMemoSteer=${canSteerMemo
                  ? (entry: DiffIdeMemo) => steerWithMemo(change.path, entry.newLine ?? entry.oldLine, entry.memo)
                  : undefined}
                onLineSteer=${canSteerMemo
                  ? (sel: DiffLineSelection, anchor: DiffAnchor) => steerWithDiffLines(change.path, [sel], anchor)
                  : undefined}
                onBatchLinesSteer=${canSteerMemo
                  ? (sels: readonly DiffLineSelection[], anchor: DiffAnchor) => steerWithDiffLines(change.path, sels, anchor)
                  : undefined}
                steerReadOnlyNotice=${steerReadOnlyNotice}
              />
            `
              : html`
              <header className="kp-files-file-head mono" data-testid="files-open-path">${openPath}</header>
              ${file.kind === 'loading' && html`<p className="kp-files-note" role="status">읽는 중…</p>`}
              ${file.kind === 'failed' && html`
                <div className="kp-files-note" data-testid="files-file-failed">
                  <span role="alert">${fileFailureText(file.error)}</span>
                  <button type="button" className="rich-code-btn" onClick=${() => readFile(openPath!, 'manual')}>다시</button>
                </div>
              `}
              ${file.kind === 'absent' && html`
                <div className="kp-files-note" data-testid="files-file-absent">
                  <span role="alert">${FILE_ABSENT_TEXT}</span>
                  <button type="button" className="rich-code-btn" onClick=${() => readFile(openPath!, 'manual')}>다시</button>
                </div>
              `}
              ${file.kind === 'unreported' && html`<p className="kp-files-note">${file.reason ?? '읽지 못했습니다.'}</p>`}
              ${file.kind === 'value' && html`
                ${lines !== null && lines.length > 0 && html`
                  <form className="kp-files-line-jump" onSubmit=${onLineJumpSubmit} data-testid="files-line-jump">
                    <label htmlFor=${lineInputId}>줄 선택</label>
                    <input
                      id=${lineInputId}
                      className="kp-files-line-input mono"
                      type="number"
                      inputMode="numeric"
                      min=${1}
                      max=${lines.length}
                      value=${lineDraft}
                      placeholder=${`1–${lines.length}`}
                      onChange=${(event: Event) => setLineDraft((event.currentTarget as HTMLInputElement).value)}
                    />
                    <button type="submit" className="rich-code-btn">줄 이동</button>
                  </form>
                `}
                <div className="kp-files-code" onClick=${onCodeClick} data-testid="files-code">
                  <${HighlightedCodeBlock}
                    source=${file.data.content}
                    rawLang=${languageTagOfPath(openPath!) ?? ''}
                    scopeKey=${openPath!}
                    firstLine=${1}
                    highlightLine=${cursorLine}
                    fold=${false}
                    ideMemos=${fileMemos}
                    onMemoSteer=${canSteerMemo
                      ? (line: number, memo: IdeMemo) => steerWithMemo(openPath!, line, memo)
                      : undefined}
                    onLineSteer=${canSteerMemo
                      ? (line: number, text: string) => steerWithCodeLines(openPath!, [{ line, text }], file.data.revision)
                      : undefined}
                    onBatchLinesSteer=${canSteerMemo
                      ? (selectedLines: readonly CodeLineSelection[]) => steerWithCodeLines(openPath!, selectedLines, file.data.revision)
                      : undefined}
                    steerReadOnlyNotice=${steerReadOnlyNotice}
                  />
                </div>
                ${cursorLine !== null && html`
                  <div className="kp-files-ask" data-testid="files-ask">
                    <span className="kp-files-ask-line mono">${cursorLine}줄</span>
                    ${names.length === 0
                      ? html`<span className="kp-files-note">이 줄에는 물을 이름이 없습니다.</span>`
                      : names.map((name) => html`
                          <button
                            key=${name.name}
                            type="button"
                            className=${`kp-files-name mono${pickedName?.name === name.name ? ' is-picked' : ''}`}
                            aria-pressed=${pickedName?.name === name.name ? 'true' : 'false'}
                            onClick=${() => { setPickedName(name); setAsk(null) }}
                          >${name.name}</button>
                        `)}
                    ${!isOperator
                      ? html`<span className="kp-files-note">이름 묻기는 운영자 세션에서만 할 수 있습니다.</span>`
                      : !covered
                        ? html`<span className="kp-files-note" data-testid="files-no-language-server">${noLanguageServerText(openPath!)}</span>`
                        : QUESTIONS.map(({ question, label }) => html`
                          <button
                            key=${question}
                            type="button"
                            className="rich-code-btn"
                            disabled=${pickedName === null}
                            data-question=${question}
                            onClick=${() => askName(question)}
                          >${label}</button>
                        `)}
                  </div>
                `}
                ${ask !== null && html`
                  <div className="kp-files-answer" aria-label="언어 서버의 답">
                    <${AnswerPanel}
                      observed=${resourceCache.observe<NameAnswer>(answerKey(ask)).value}
                      onOpenLocation=${(path: string, line: number) => openFile(path, line)}
                      onRetry=${() => void loadNameAnswer(ask, 'manual')}
                    />
                  </div>
                `}
              `}
            `}
      </section>

      <div className="kp-files-side">
      ${openPath !== null && html`
        <section className="kp-files-pane kp-history" aria-label="파일 이력">
          <header className="kp-history-head">
            <h3>이력</h3>
            <button type="button" className="rich-code-btn" onClick=${() => rereadHistory(openPath)}>새로 읽기</button>
          </header>
          <${FileHistoryPanel}
            observed=${resourceCache.observe<readonly FileCommit[]>(historyKey(keeperName, openPath)).value}
            picked=${comparison}
            onPick=${(next: FileComparison) => compare(openPath, next)}
            onRetry=${() => void loadFileHistory(keeperName, openPath, 'manual')}
          />
        </section>
      `}
      <section className="kp-files-pane kp-files-outline-pane kp-outline" aria-label="파일 개요">
        ${openTarget === null || (openTarget.kind === 'shared' && !isOperator)
          ? html`<p className="kp-outline-note">파일을 열면 개요가 보입니다.</p>`
          : openShared !== null
            ? html`<p className="kp-outline-note" data-testid="files-outline-shared">공유 폴더 파일은 언어 서버 개요를 쓰지 않습니다.</p>`
            : !isOperator
              ? html`<p className="kp-outline-note" data-testid="files-outline-operator-only">개요는 운영자 세션에서만 볼 수 있습니다.</p>`
              : !covered
                ? html`<p className="kp-outline-note" data-testid="files-outline-no-server">${noLanguageServerText(openPath!)}</p>`
                : outlineAskedFor !== openPath
                  ? html`<p className="kp-outline-note">
                      <button type="button" className="rich-code-btn" data-testid="files-outline-ask" onClick=${() => askOutline(openPath!)}>개요 보기</button>
                    </p>`
                  : html`<${OutlinePanel}
                      observed=${resourceCache.observe<readonly OutlineSymbol[]>(outlineKey(keeperName, openPath!)).value}
                      picked=${cursorLine}
                      canJump=${true}
                      onPick=${pickOutlineLine}
                      onRetry=${() => void loadOutline(keeperName, openPath!, 'manual')}
                    />`}
      </section>
      </div>
    </div>
  `
}
