/**
 * Entity Tab: `Files` (`/keepers/:name/files`)
 *
 * The Keeper's tree on the left, the open file in the middle, its outline on
 * the right. A row of the file picks a line; the names on that line can be
 * asked about (definition, hover, references) of the Keeper's language
 * server. A definition or reference inside the tree opens there.
 *
 * The language server is asked only when the operator asks: the outline
 * when its button is pressed, a name when a question is pressed. Each
 * question starts a server in the Keeper's sandbox and holds the endpoint
 * while it runs, so opening files does not ask, and a file no server covers
 * is not asked about at all.
 *
 * Reads: see keeper-files-api.ts and keeper-code-outline.ts. The tree,
 * file and children reads are open to a session that reads the workspace;
 * the language server's questions are the operator's.
 */

import { html } from '../../lib/html'
import { useEffect, useState, type MouseEvent as ReactMouseEvent } from 'react'
import { HighlightedCodeBlock } from '../../components/common/rich-code-preview'
import { languageTagOfPath } from '../../components/common/source-payload'
import { authSession, canAccessAdmin, resourceCache, sessionEpoch, type Observed } from '../../core'
import { sharedStoragePath } from '../../routes/paths'
import { accessLabel, identityWarning, storageNotice, useSharedStorage } from '../shared-storage'
import { OutlinePanel, loadOutline, outlineKey, type OutlineSymbol } from './keeper-code-outline'
import {
  FILE_ABSENT_TEXT,
  TREE_ABSENT_TEXT,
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
import './keeper-code-outline.css'
import './keeper-files.css'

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
      // under it answers an empty level instead).
      return html`
        <div className="kp-files-note" role="alert" data-testid="files-tree-absent">
          <span>${TREE_ABSENT_TEXT}</span>
          <button type="button" className="rich-code-btn" onClick=${retry}>다시</button>
        </div>
      `
    case 'unreported':
      return html`
        <p className="kp-files-note">
          ${observed.reason ?? '아직 읽지 않았어요.'}
          <button type="button" className="rich-code-btn" onClick=${retry}>읽기</button>
        </p>
      `
    case 'failed':
      return html`
        <div className="kp-files-note" role="alert" data-testid="files-tree-failed">
          <span>${treeFailureText(observed.error)}</span>
          <button type="button" className="rich-code-btn" onClick=${retry}>다시</button>
        </div>
      `
    case 'value':
      if (observed.data.length === 0) {
        return html`<p className="kp-files-note" data-testid="files-tree-empty">${props.depth === 0 ? '파일이 없어요.' : '비어 있어요.'}</p>`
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
                  <span className="kp-files-label">${node.label}</span>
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
      return html`<p className="kp-files-note">${observed.reason ?? '답이 없어요.'}</p>`
    case 'failed':
      return html`
        <div className="kp-files-note" role="alert" data-testid="files-answer-failed">
          <span>${answerFailureText(observed.error)}</span>
          <button type="button" className="rich-code-btn" onClick=${props.onRetry}>다시</button>
        </div>
      `
    case 'value': {
      const answer = observed.data
      if (answer.kind === 'hover') {
        return answer.text === null
          ? html`<p className="kp-files-note" data-testid="files-answer-empty">이 자리에 대해 언어 서버가 할 말이 없어요.</p>`
          : html`<pre className="kp-files-hover mono" data-testid="files-answer-hover">${answer.text}</pre>`
      }
      if (answer.locations.length === 0) {
        return html`<p className="kp-files-note" data-testid="files-answer-empty">찾은 곳이 없어요.</p>`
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

function KeeperSharedFolders({ keeperName }: KeeperFilesTabProps) {
  const inventory = useSharedStorage()
  const notice = storageNotice(inventory)
  const entries = inventory.kind === 'value' ? inventory.data.sharedStorage.flatMap(folder => {
    const grant = folder.grants.find(g => g.keeperName === keeperName)
    if (!grant) return []
    const unverifiedLabel = folder.backend === 'S3' ? '자격 증명 확인 필요' : '경로 확인 필요'
    const warning = identityWarning(grant) ?? (folder.directoryVerified ? null : unverifiedLabel)
    return [html`
      <li key=${folder.name}>${folder.name} · ${warning ?? accessLabel(grant)}</li>
    `]
  }) : []
  return html`
    <section className="kp-shared-folders">
      <a href=${`#${sharedStoragePath(keeperName)}`}>공유 폴더 · Storage</a>
      ${notice && html`<div role="status">${notice}</div>`}
      ${entries.length > 0
        ? html`<ul>${entries}</ul>`
        : !notice && html`<div>등록된 공유 폴더가 없습니다.</div>`}
    </section>
  `
}

function KeeperFilesView({ keeperName }: KeeperFilesTabProps) {
  const isOperator = canAccessAdmin(authSession.value)
  const [expanded, setExpanded] = useState<ReadonlySet<string>>(() => new Set())
  const [openPath, setOpenPath] = useState<string | null>(null)
  const [cursorLine, setCursorLine] = useState<number | null>(null)
  const [pickedName, setPickedName] = useState<LineName | null>(null)
  const [ask, setAsk] = useState<NameAsk | null>(null)
  // The file whose outline the operator asked for; another file shows the
  // button again.
  const [outlineAskedFor, setOutlineAskedFor] = useState<string | null>(null)

  // The cache is the system kept in step with; it dedupes and keeps the TTL.
  useEffect(() => {
    void loadLevel(keeperName, '', 'mount')
  }, [keeperName])

  const pickLine = (line: number | null) => {
    setCursorLine(line)
    setPickedName(null)
    setAsk(null)
  }

  const openFile = (path: string, line: number | null) => {
    setOpenPath(path)
    pickLine(line)
    void loadFile(keeperName, path, 'mount')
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

  const askName = (question: NameQuestion) => {
    if (openPath === null || cursorLine === null || pickedName === null) return
    const next: NameAsk = { keeper: keeperName, path: openPath, line: cursorLine, name: pickedName, question }
    setAsk(next)
    void loadNameAnswer(next, 'mount')
  }

  const file: Observed<FilesFileRead> | null =
    openPath === null ? null : resourceCache.observe<FilesFileRead>(fileKey(keeperName, openPath)).value
  const lines = file?.kind === 'value' ? fileLines(file.data.content) : null
  const cursorText = lines !== null && cursorLine !== null ? lines[cursorLine - 1] ?? null : null
  const names = cursorText === null ? [] : namesOnLine(cursorText)
  const covered = openPath !== null && languageServerCovers(openPath)

  // A click on a row of the code block picks its line; the block numbers
  // rows from 1 and marks the picked one.
  const onCodeClick = (event: ReactMouseEvent) => {
    const target = event.target
    if (!(target instanceof Element)) return
    const row = target.closest('[data-row]')
    const index = row === null ? Number.NaN : Number(row.getAttribute('data-row'))
    if (Number.isInteger(index)) pickLine(index + 1)
  }

  return html`
    <div className="kp-scroll-pane kp-files" data-keeper-tab="files">
      <nav className="kp-files-pane kp-files-tree-pane" aria-label="Keeper 파일 트리">
        ${isOperator && html`<${KeeperSharedFolders} keeperName=${keeperName} />`}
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

      <section className="kp-files-pane kp-files-file-pane" aria-label="열린 파일">
        ${openPath === null || file === null
          ? html`<p className="kp-files-note">왼쪽에서 파일을 고르세요.</p>`
          : html`
              <header className="kp-files-file-head mono" data-testid="files-open-path">${openPath}</header>
              ${file.kind === 'loading' && html`<p className="kp-files-note" role="status">읽는 중…</p>`}
              ${file.kind === 'failed' && html`
                <div className="kp-files-note" role="alert" data-testid="files-file-failed">
                  <span>${fileFailureText(file.error)}</span>
                  <button type="button" className="rich-code-btn" onClick=${() => void loadFile(keeperName, openPath, 'manual')}>다시</button>
                </div>
              `}
              ${file.kind === 'absent' && html`
                <div className="kp-files-note" role="alert" data-testid="files-file-absent">
                  <span>${FILE_ABSENT_TEXT}</span>
                  <button type="button" className="rich-code-btn" onClick=${() => void loadFile(keeperName, openPath, 'manual')}>다시</button>
                </div>
              `}
              ${file.kind === 'unreported' && html`<p className="kp-files-note">${file.reason ?? '읽지 못했어요.'}</p>`}
              ${file.kind === 'value' && html`
                <div className="kp-files-code" onClick=${onCodeClick} data-testid="files-code">
                  <${HighlightedCodeBlock}
                    source=${file.data.content}
                    rawLang=${languageTagOfPath(openPath) ?? ''}
                    firstLine=${1}
                    highlightLine=${cursorLine}
                    fold=${false}
                  />
                </div>
                ${cursorLine !== null && html`
                  <div className="kp-files-ask" data-testid="files-ask">
                    <span className="kp-files-ask-line mono">${cursorLine}줄</span>
                    ${names.length === 0
                      ? html`<span className="kp-files-note">이 줄에는 물을 이름이 없어요.</span>`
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
                      ? html`<span className="kp-files-note">이름 묻기는 운영자 세션에서만 할 수 있어요.</span>`
                      : !covered
                        ? html`<span className="kp-files-note" data-testid="files-no-language-server">${noLanguageServerText(openPath)}</span>`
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

      <section className="kp-files-pane kp-files-outline-pane kp-outline" aria-label="파일 개요">
        ${openPath === null
          ? html`<p className="kp-outline-note">파일을 열면 개요가 보여요.</p>`
          : !isOperator
            ? html`<p className="kp-outline-note" data-testid="files-outline-operator-only">개요는 운영자 세션에서만 볼 수 있어요.</p>`
            : !covered
              ? html`<p className="kp-outline-note" data-testid="files-outline-no-server">${noLanguageServerText(openPath)}</p>`
              : outlineAskedFor !== openPath
                ? html`<p className="kp-outline-note">
                    <button type="button" className="rich-code-btn" data-testid="files-outline-ask" onClick=${() => askOutline(openPath)}>개요 보기</button>
                  </p>`
                : html`<${OutlinePanel}
                    observed=${resourceCache.observe<readonly OutlineSymbol[]>(outlineKey(keeperName, openPath)).value}
                    picked=${cursorLine}
                    canJump=${true}
                    onPick=${pickLine}
                    onRetry=${() => void loadOutline(keeperName, openPath, 'manual')}
                  />`}
      </section>
    </div>
  `
}
