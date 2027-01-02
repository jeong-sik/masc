/** 「코드 받기」: a draft as code for a site or an app, with what to do so that it stands there. */

import { Fragment, useEffect, useId, useRef, useState, type ChangeEvent, type MouseEvent } from 'react'
import { createPortal } from 'react-dom'
import './design-code.css'
import { triggerBlobDownload } from '../../api/attachments'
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
import { BuildRequest } from './design-build-request'
import { KITS, needed, PLACES, type Kit, type Lines } from './design-kits'
import type { Line, Reply } from './design-line'
import { allOf, codeOf, filesOf, readFile, readTar, someOf, type Content, type Cut } from './design-release-content'
import { choiceOf } from './design-store'

/** Whoever takes the code of one design for an app takes that of the next one for the same app. */
const lastKit = persistentSignal<string>({ key: 'dashboard:design-board:kit', defaultValue: 'web' })
const startIn = (begin: readonly Start[] = []): Start | undefined => begin.find(({ kit }) => kit === lastKit.value) ?? begin[0]

/** A longer text takes a browser too long to colour. */
const MOST_COLOURED = 100_000
/** The shared list of languages has no web pages and no scripts of Gradle. */
const languageOf = (path: string) => (path.endsWith('.html') ? 'html' : path.endsWith('.kts') ? 'kt' : languageTagOfPath(path) ?? '')
/** The folder of a file, or none for one that lies beside the folders. */
const folderOf = (path: string) => (path.includes('/') ? path.slice(0, path.indexOf('/')) : '')

/** Why nothing was read, where no answer says so. */
const unread = () => err(globalThis.isSecureContext === false ? 'HTTPS 또는 localhost에서만 열 수 있습니다.' : '코드를 읽지 못했습니다.')

interface Tar {
  readonly line: Line
  readonly code: Code
  readonly cut: Cut
  readonly name: string
}
type Saving =
  | { readonly kind: 'ready' }
  /** `share` is how much of it is here, from 0 to 1. */
  | { readonly kind: 'coming'; readonly share: number }
  | { readonly kind: 'failed'; readonly say: string }

/** Fetches a tar at one press, and saves it. */
function Download({ line, code, cut, name, say, className }: Tar & { say: string; className?: string }) {
  const [saving, set] = useState<Saving>({ kind: 'ready' })
  const request = useRef(0)
  useEffect(() => () => { request.current += 1 }, [])

  async function save() {
    const turn = ++request.current
    const current = () => turn === request.current
    const come = (share: number) => set({ kind: 'coming', share })
    come(0)
    const reply = await readTar(line, code, cut, current, come).catch(unread)
    if (!reply || !current()) return
    set(reply.ok ? { kind: 'ready' } : { kind: 'failed', say: reply.error })
    if (reply.ok) triggerBlobDownload(reply.value, name)
  }
  return html`
    <button type="button" className=${className} aria-disabled=${saving.kind === 'coming'}
      onClick=${() => { if (saving.kind !== 'coming') void save() }}>
      ${saving.kind === 'coming' ? `내려받는 중 ${Math.floor(saving.share * 100)}%` : `${say} · ${formatBytes(cut.bytes)}`}
    </button>
    ${saving.kind === 'failed' && html`<p role="alert">${saving.say}</p>`}`
}

/** Where some lines go, and the lines to copy. */
function Step({ at, language, code }: Omit<Lines, 'at'> & { at: Lines['at'] | 'ask' }) {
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
      <pre className=${at === 'ask' ? 'db-code-ask' : undefined} tabIndex=${0}><code>${code.split('\n').map((line, index) => html`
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
  /** The name of a file with it, without what stands after that. */
  readonly saves: string
  /** None for a draft. */
  readonly version?: string
  readonly code: Code
}
const ofDraft = (design: string, draft: number, code: Code): Source =>
  ({ called: `시안 ${draft}`, saves: `${design}-draft-${draft}`, code })
const ofRelease = (design: string, { version }: Release, code: Code): Source =>
  ({ called: version, saves: `${design}-${version}`, version, code })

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
  /** Whoever waits for the draft of a release can look at that release. */
  | { readonly kind: 'waiting'; readonly say: string; readonly old?: Source }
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

export function TakeCode({ board, design, draft, release, className }: Props) {
  const { line } = board
  const [panel, set] = useState<Panel | null>(null)
  const title = useId(), byHand = useId()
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
    void ask(current).catch(unread).then(reply => {
      if (reply && current()) show(reply)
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
    set({ kind: 'waiting', say: '코드를 묶고 있습니다.', old })
    load(current => codeOf(line, design, draft, current), reply => {
      if (reply.ok) begin({ source: ofDraft(design, draft, reply.value), other: old })
      else if (old) begin({ source: old, missed: reply.error })
      else set({ kind: 'failed', say: reply.error })
    })
  }

  /** The release that this draft went out as. The studio lets it out again only after a person chose it again. */
  function wentOut(): Release | undefined {
    const known = board.store.design(design).peek()
    if (known.kind !== 'known') return
    const round = choiceOf(known.value, draft)?.round
    return known.value.releases.find(one => one.draft === draft && one.chosen?.round === round)
  }

  function open() {
    const out = release ?? wentOut()
    if (!out) return pack()
    set({ kind: 'waiting', say: '파일 목록을 읽고 있습니다.' })
    load(current => filesOf(line, design, out, current), reply => {
      if (!reply.ok) return release ? set({ kind: 'failed', say: reply.error }) : pack()
      const source = ofRelease(design, out, reply.value)
      if (!source.code.begin) pack(source)
      else if (release) begin({ source })
      else pack()
    })
  }

  const asItWentOut = (old: Source, other?: Source) =>
    html`<button type="button" onClick=${() => begin({ source: old, other })}>${old.called} 그대로 보기</button>`
  /** Which of the two it is, and the way to the other one. */
  function said({ source, other, missed }: Choice) {
    if (source.code.begin) {
      return other && html`<p>${other.called}에서는 넣는 방법을 보여 드릴 수 없어 ${source.called}에서 새로 묶었습니다. ${asItWentOut(other, source)}</p>`
    }
    const anew = other ? () => begin({ source: other, other: source }) : () => pack(source)
    return missed === undefined
      ? html`<p>내보낸 그대로입니다. <button type="button" onClick=${anew}>시안 ${draft}에서 새로 묶은 코드 보기</button></p>`
      : html`<p><span role="alert">전에 내보낸 판을 보여 드립니다. 새로 묶지 못했습니다. ${missed}</span> <button type="button" onClick=${anew}>다시 묶기</button></p>`
  }

  function whole(shown: Shown) {
    const { source: { code, saves, version }, other, start, file, content } = shown, { files } = code, kit = start && KITS[start.kit]
    // A Keeper that asks for this draft gets the other release, which does not say how to begin.
    const isForKeepers = other === undefined
    const folders = [...new Set([folderOf(start?.opens ?? ''), ...files.map(({ path }) => folderOf(path))])]
    const all: Tar = { line, code, cut: allOf(code), name: `${saves}.tar` }
    return html`
      ${said(shown)}
      ${start === undefined || kit === undefined ? html`<div><${Download} key=${code.tar} className="db-code-main" say="내려받기" ...${all} /></div>` : html`
        <${SegmentedControl} className="db-code-kits" ariaLabel="플랫폼" value=${start.kit}
          options=${(code.begin ?? []).map(({ kit: value }) => ({ value, label: KITS[value].name }))}
          onChange=${(next: Kit) => { lastKit.value = next; begin(shown) }} />
        ${start.needs.length > 0 && html`<p className="db-code-needs">${start.needs.map(needed).join(', ')}</p>`}
        ${isForKeepers && html`<${BuildRequest} board=${board} design=${design} draft=${draft} version=${version} kit=${start.kit} />`}
        <section className="db-code-way" aria-labelledby=${isForKeepers ? byHand : undefined}>
          ${isForKeepers && html`<h3 id=${byHand}>직접 넣기</h3>`}
          <ol className="db-code-steps" role="list">
            <li>
              <p>내려받은 묶음을 풀고, <code>${design}</code> 폴더를 ${kit.folder}</p>
              <${Download} key=${`${code.tar} ${start.kit}`} className="db-code-main" say="내려받기"
                ...${{ ...all, cut: someOf(code, start.takes), name: `${saves}-${start.kit}.tar` }} />
            </li>
            ${start.writes.map((lines, index) => html`<${Step} key=${`${start.kit} ${index}`} ...${lines} />`)}
            ${kit.ask && html`<${Step} key=${start.kit} at="ask" language="text" code=${kit.ask(design)} />`}
          </ol>
        </section>`}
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
          ${start && html`<${Download} key=${code.tar} say="모든 파일 받기" ...${all} />`}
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
        ${panel.kind === 'waiting' ? html`
            <p className="db-code-waiting" role="status"><${InlineSpinner} size="md" /> ${panel.say}</p>
            ${panel.old && html`<p>${asItWentOut(panel.old)}</p>`}`
          : panel.kind === 'failed' ? html`<p><span role="alert">${panel.say}</span> <button type="button" onClick=${open}>다시 시도</button></p>`
          : whole(panel.shown)}
      <//>`, document.body)}
  `
}
