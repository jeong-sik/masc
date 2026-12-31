/** 「코드 받기」: a draft as code for a site or an app, with what to do so that it stands there. */

import { Fragment, useEffect, useId, useRef, useState, type ChangeEvent, type MouseEvent } from 'react'
import { createPortal } from 'react-dom'
import './design-code.css'
import { DialogOverlay } from '../../components/common/dialog'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { HighlightedCodeBlock } from '../../components/common/rich-code-preview'
import { languageTagOfPath, sourceBody } from '../../components/common/source-payload'
import { codeLineContent, useCodeTokens } from '../../components/common/use-code-tokens'
import { useCopyFeedback } from '../../components/common/use-copy-feedback'
import { SegmentedControl } from '../../components/primitives/segmented-control'
import { html } from '../../lib/html'
import { persistentSignal } from '../../lib/persisted-ui-signal'
import { err } from '../../lib/result'
import { formatBytes } from '../settings/settings-number-format'
import type { Code, Release, ReleasedFile, Start } from './design-answers'
import type { Board } from './design-board'
import type { Reply } from './design-line'
import type { Shelf } from './design-pictures'
import { codeOf, filesOf, readFile, type Content } from './design-release-content'

type Kit = Start['kit']
type Lines = Start['writes'][number]

/** What each kind of code is called here, and where its folder goes. */
const KITS: Readonly<Record<Kit, { readonly name: string; readonly folder: string }>> = {
  'web': { name: '웹', folder: '페이지 옆에 둡니다.' },
  'react': { name: 'React', folder: '소스 폴더에 넣습니다.' },
  'swiftui': { name: 'iOS', folder: 'Xcode의 File → Add Package Dependencies… → Add Local…에서 고릅니다.' },
  'compose': { name: 'Android', folder: '앱 프로젝트에 넣습니다.' },
  'react-native': { name: 'React Native', folder: '소스 폴더에 넣습니다.' },
  'flutter': { name: 'Flutter', folder: '앱 폴더에 넣습니다.' },
}
/** What to do with lines that name no file. */
const PLACES: Readonly<Record<Extract<Lines['at'], string>, string>> = {
  'start': '앱이 시작하는 파일에 한 번만 적습니다.',
  'page': '디자인을 보여 줄 곳에 적습니다.',
  'shell': '터미널을 열고 앱 폴더에서 실행합니다.',
  'shell-without-expo': 'Expo 없이 만든 앱이면 앱 폴더에서 먼저 실행합니다.',
}
const needed = ({ name, from, or }: Start['needs'][number]) => `${name} ${from} 이상${or ? ` 또는 ${or.name} ${or.from} 이상` : ''}`
/** Whoever takes the code of one design for an app takes that of the next one for the same app. */
const lastKit = persistentSignal<string>({ key: 'dashboard:design-board:kit', defaultValue: 'web' })
const startIn = (begin: readonly Start[] = []): Start | undefined => begin.find(({ kit }) => kit === lastKit.value) ?? begin[0]

/** A longer text takes a browser too long to colour. */
const MOST_COLOURED = 100_000
/** The shared list of languages has no web pages and no scripts of Gradle. */
const languageOf = (path: string) => (path.endsWith('.html') ? 'html' : path.endsWith('.kts') ? 'kt' : languageTagOfPath(path) ?? '')
/** The folder of a file, or none for one that lies beside the folders. */
const folderOf = (path: string) => (path.includes('/') ? path.slice(0, path.indexOf('/')) : '')

/** Fetches the whole tar when it is asked for, and saves it as soon as it is here. */
function Download({ shelf, tar, name, bytes }: { shelf: Shelf; tar: string; name: string; bytes: number }) {
  const [tries, setTries] = useState(0)
  const link = useRef<HTMLAnchorElement>(null)
  const file = shelf.picture(tar).value
  const here = file.kind === 'here'
  useEffect(() => {
    if (tries === 0) return
    const drop = shelf.want([tar])
    shelf.retry()
    return drop
  }, [shelf, tar, tries])
  useEffect(() => {
    if (tries === 0 || !here) return
    // The button that asked for it is gone, and the focus went to the window or to the page.
    if (document.activeElement?.contains(link.current)) link.current?.focus({ preventScroll: true })
    link.current?.click()
  }, [tries, here])

  const say = `내려받기 · ${formatBytes(bytes)}`
  if (here) return html`<a ref=${link} className="db-code-main" href=${file.url} download=${name}>${say}</a>`
  const coming = tries > 0 && file.kind === 'coming'
  return html`
    <button type="button" className="db-code-main" aria-disabled=${coming} onClick=${() => { if (!coming) setTries(tries + 1) }}>
      ${coming ? `내려받는 중 ${Math.floor(file.share * 100)}%` : say}
    </button>
    ${file.kind === 'failed' && html`<p role="alert">${file.say}</p>`}`
}

/** Where some lines go, and the lines to copy. */
function Step({ at, language, code }: Lines) {
  const tokens = useCodeTokens(code, language)
  const { feedback, copy } = useCopyFeedback({ recordFailure: true })
  const button = useId(), place = useId()
  return html`
    <li>
      <p id=${place}>${typeof at === 'string' ? PLACES[at] : html`<code>${at.file}</code>에 적습니다.`}</p>
      <button type="button" id=${button} aria-labelledby=${`${button} ${place}`} aria-live="polite"
        onClick=${({ currentTarget }: MouseEvent<HTMLButtonElement>) => { void copy('default', code, currentTarget.parentElement ?? undefined) }}>
        ${feedback === null ? '복사' : feedback.ok ? '복사됨' : '복사 안 됨'}
      </button>
      <pre tabIndex=${0}><code>${code.split('\n').map((line, index) => html`
        <${Fragment} key=${index}>${index > 0 && '\n'}${codeLineContent(tokens, index, line)}<//>`)}</code></pre>
    </li>`
}

/** Saves the file that is open. It stands there before the file has come, and is a link from then on. */
function Save({ file, blob }: { file: ReleasedFile; blob: Blob | undefined }) {
  const link = useRef<HTMLAnchorElement>(null)
  useEffect(() => {
    const anchor = link.current
    if (!anchor || !blob) return
    const url = URL.createObjectURL(blob)
    anchor.href = url
    return () => {
      anchor.removeAttribute('href')
      URL.revokeObjectURL(url)
    }
  }, [blob])
  return html`<a ref=${link} download=${file.path.split('/').at(-1)}>이 파일 받기 · ${formatBytes(file.bytes)}</a>`
}

function FileText({ path, text }: { path: string; text: string | undefined }) {
  if (text === undefined) return html`<p>미리 볼 수 없는 형식입니다. 파일을 내려받아 열어 주세요.</p>`
  if (text.length === 0) return html`<p>빈 파일입니다.</p>`
  return text.length > MOST_COLOURED ? html`<pre className="db-code-plain" aria-label=${path} tabIndex=${0}><code>${text}</code></pre>`
    : html`<${HighlightedCodeBlock} source=${sourceBody(text)} rawLang=${languageOf(path)} fold=${false} />`
}

/** Code to take: that of a draft as the studio makes it now, or that of a release as it went out. */
interface Source {
  readonly called: string
  readonly saves: string
  readonly code: Code
}
const ofDraft = (design: string, draft: number, code: Code): Source =>
  ({ called: `시안 ${draft}`, saves: `${design}-draft-${draft}.tar`, code })
const ofRelease = (design: string, { version }: Release, code: Code): Source =>
  ({ called: version, saves: `${design}-${version}.tar`, code })

interface Choice {
  readonly source: Source
  /** A release that does not say how to begin has its draft made anew beside it. This is the one of the two that is not open. */
  readonly other?: Source
  /** Why its draft could not be made anew. */
  readonly missed?: string
}
interface Shown extends Choice {
  readonly start: Start | undefined
  readonly file: ReleasedFile
  /** None while the file is read. */
  readonly content: Reply<Content> | null
}
type Panel =
  | { readonly kind: 'waiting'; readonly say: string }
  | { readonly kind: 'failed'; readonly say: string }
  | { readonly kind: 'open'; readonly shown: Shown }

interface Props {
  readonly board: Board
  readonly design: string
  readonly draft: number
  /** The release of it that somebody asks for. Without one the studio makes the code of the draft. */
  readonly release?: Release
  readonly className: string
}

export function TakeCode({ board: { line, shelf }, design, draft, release, className }: Props) {
  const [panel, set] = useState<Panel | null>(null)
  const title = useId()
  const request = useRef(0)
  useEffect(() => () => { request.current += 1 }, [])

  function close() {
    request.current += 1
    set(null)
  }

  /** The latest of these is the one that shows. */
  function load<T>(ask: (current: () => boolean) => Promise<Reply<T> | null>, show: (reply: Reply<T>) => void) {
    const turn = ++request.current
    const current = () => turn === request.current
    void ask(current).then(reply => {
      if (reply && current()) show(reply)
    }).catch(() => {
      if (current()) show(err(globalThis.isSecureContext === false
        ? 'HTTPS 또는 localhost에서만 열 수 있습니다.' : '코드를 읽지 못했습니다.'))
    })
  }

  function read(shown: Omit<Shown, 'content'>) {
    set({ kind: 'open', shown: { ...shown, content: null } })
    load(current => readFile(line, shown.source.code, shown.file, current), content => set({ kind: 'open', shown: { ...shown, content } }))
  }

  /** Its files, from the one that somebody reads first. */
  function begin({ source, other, missed }: Choice) {
    const { code } = source, start = startIn(code.begin), first = start?.opens ?? 'DESIGN.md'
    read({ source, other, missed, start, file: code.files.find(({ path }) => path === first) ?? code.files[0] })
  }

  /** A release that is there already still shows where its draft cannot be made anew. */
  function pack(old?: Source) {
    set({ kind: 'waiting', say: '코드를 묶고 있습니다.' })
    load(current => codeOf(line, design, draft, current), reply => {
      if (reply.ok) begin({ source: ofDraft(design, draft, reply.value), other: old })
      else if (old) begin({ source: old, missed: reply.error })
      else set({ kind: 'failed', say: reply.error })
    })
  }

  function open() {
    if (!release) return pack()
    set({ kind: 'waiting', say: '파일 목록을 읽고 있습니다.' })
    load(current => filesOf(line, design, release, current), reply => {
      if (!reply.ok) return set({ kind: 'failed', say: reply.error })
      const source = ofRelease(design, release, reply.value)
      if (source.code.begin) begin({ source })
      else pack(source)
    })
  }

  /** Which of the two it is, and the way to the other one. */
  function said({ source, other, missed }: Choice) {
    if (missed !== undefined) {
      return html`<p><span role="alert">전에 내보낸 판을 보여 드립니다. 새로 묶지 못했습니다. ${missed}</span> <button type="button" onClick=${() => pack(source)}>다시 묶기</button></p>`
    }
    if (other === undefined) return null
    const [say, way] = source.code.begin
      ? [`${other.called}에는 넣는 방법이 적혀 있지 않아 ${source.called}에서 새로 묶었습니다.`, `${other.called} 그대로 보기`]
      : ['내보낸 그대로입니다.', `${other.called}에서 새로 묶은 코드 보기`]
    return html`<p>${say} <button type="button" onClick=${() => begin({ source: other, other: source })}>${way}</button></p>`
  }

  function whole(shown: Shown) {
    const { source: { code, saves }, start, file, content } = shown, { files } = code, kit = start && KITS[start.kit]
    const folders = [...new Set([folderOf(start?.opens ?? ''), ...files.map(({ path }) => folderOf(path))])]
    const download = html`<${Download} key=${code.tar} shelf=${shelf} tar=${code.tar} name=${saves} bytes=${code.bytes} />`
    return html`
      ${said(shown)}
      ${start === undefined || kit === undefined ? html`<div>${download}</div>` : html`
        <${SegmentedControl} className="db-code-kits" ariaLabel="플랫폼" value=${start.kit}
          options=${(code.begin ?? []).map(({ kit: value }) => ({ value, label: KITS[value].name }))}
          onChange=${(next: Kit) => { lastKit.value = next; begin(shown) }} />
        ${start.needs.length > 0 && html`<p className="db-code-needs">${start.needs.map(needed).join(', ')}</p>`}
        <ol className="db-code-steps" role="list">
          <li>
            <p>내려받은 묶음을 풀고, <code>${design}</code> 폴더를 ${kit.folder}</p>
            ${download}
          </li>
          ${start.writes.map((lines, index) => html`<${Step} key=${`${start.kit} ${index}`} ...${lines} />`)}
        </ol>`}
      <section className="db-code-read" aria-label="코드 보기">
        <div className="db-code-file">
          <select aria-label="파일 선택" value=${file.path}
            onChange=${({ currentTarget }: ChangeEvent<HTMLSelectElement>) => {
              const next = files.find(({ path }) => path === currentTarget.value)
              if (next) read({ ...shown, file: next })
            }}>
            ${folders.map(folder => {
              const inside = files.filter(({ path }) => folderOf(path) === folder).map(({ path }) => html`<option key=${path} value=${path}>${path}</option>`)
              return folder === '' ? inside : html`<optgroup key=${folder} label=${folder}>${inside}</optgroup>`
            })}
          </select>
          <${Save} file=${file} blob=${content?.ok ? content.value.blob : undefined} />
        </div>
        ${content === null ? html`<p role="status">파일을 읽고 있습니다.</p>`
          : content.ok ? html`<${FileText} key=${file.sha} path=${file.path} text=${content.value.text} />`
          : html`<p><span role="alert">${content.error}</span> <button type="button" onClick=${() => read(shown)}>다시 읽기</button></p>`}
      </section>`
  }

  return html`
    <button type="button" className=${className} aria-haspopup="dialog" onClick=${open}>코드 받기</button>
    ${panel && createPortal(html`
      <${DialogOverlay} labelledBy=${title} onClose=${close} overlayClass="db-code-overlay" panelClass="db-code-panel">
        <header>
          <h2 id=${title}>${design} ${panel.kind === 'open' ? panel.shown.source.called : '코드'}</h2>
          <button type="button" onClick=${close}>닫기</button>
        </header>
        ${panel.kind === 'waiting' ? html`<p className="db-code-waiting" role="status"><${InlineSpinner} size="md" /> ${panel.say}</p>`
          : panel.kind === 'failed' ? html`<p><span role="alert">${panel.say}</span> <button type="button" onClick=${open}>다시 시도</button></p>`
          : whole(panel.shown)}
      <//>`, document.body)}
  `
}
