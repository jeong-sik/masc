import { useEffect, useId, useRef, useState, type ChangeEvent } from 'react'
import { createPortal } from 'react-dom'
import { DialogOverlay } from '../../components/common/dialog'
import { html } from '../../lib/html'
import { err } from '../../lib/result'
import { formatBytes } from '../settings/settings-number-format'
import type { Release, ReleasedFile } from './design-answers'
import type { Line, Reply } from './design-line'
import { listFiles, readFile, type Content } from './design-release-content'
import './design-release-files.css'

type Selected = { readonly file: ReleasedFile; readonly content: Reply<Content> | null }
type Panel =
  | { readonly kind: 'opening' }
  | { readonly kind: 'failed'; readonly say: string }
  | { readonly kind: 'open'; readonly files: readonly ReleasedFile[]; readonly selected?: Selected }

function Preview({ file, content }: { file: ReleasedFile; content: Content }) {
  const link = useRef<HTMLAnchorElement>(null)
  useEffect(() => {
    const anchor = link.current
    if (!anchor) return
    const url = URL.createObjectURL(content.blob)
    anchor.href = url
    return () => URL.revokeObjectURL(url)
  }, [content.blob])
  return html`
    <div className="db-file-details">
      <span>${formatBytes(file.bytes)}</span>
      <a ref=${link} download=${file.path.split('/').at(-1)}>이 파일 받기</a>
    </div>
    ${content.text === undefined ? html`<p>미리 볼 수 없는 형식입니다. 파일을 내려받아 열어 주세요.</p>`
      : content.text.length === 0 ? html`<p>빈 파일입니다.</p>`
      : html`<pre aria-label=${file.path} tabIndex=${0}><code>${content.text}</code></pre>`}
  `
}

interface Props { readonly line: Line; readonly design: string; readonly release: Release }

export function ReleaseFiles({ line, design, release }: Props) {
  const [panel, set] = useState<Panel | null>(null)
  const title = useId()
  const request = useRef(0)
  useEffect(() => () => { request.current += 1 }, [])

  function close() {
    request.current += 1
    set(null)
  }

  function load<T>(ask: (current: () => boolean) => Promise<Reply<T> | null>, show: (reply: Reply<T>) => Panel) {
    const turn = ++request.current
    const current = () => turn === request.current
    void ask(current).then(reply => {
      if (reply && current()) set(show(reply))
    }).catch(() => {
      if (current()) set(show(err(globalThis.isSecureContext === false
        ? 'HTTPS 또는 localhost에서만 열 수 있습니다.' : '발행한 파일을 열지 못했습니다.')))
    })
  }

  function open() {
    set({ kind: 'opening' })
    load(current => listFiles(line, design, release, current), reply =>
      reply.ok ? { kind: 'open', files: reply.value } : { kind: 'failed', say: reply.error })
  }

  function browser(files: readonly ReleasedFile[], selected?: Selected) {
    function choose(file: ReleasedFile) {
      set({ kind: 'open', files, selected: { file, content: null } })
      load(current => readFile(line, release, file, current), content => ({ kind: 'open', files, selected: { file, content } }))
    }
    return html`
      <select aria-label="파일 선택" value=${selected?.file.path ?? ''}
        onChange=${({ currentTarget }: ChangeEvent<HTMLSelectElement>) => {
          const file = files.find(item => item.path === currentTarget.value)
          if (file) choose(file)
        }}>
        <option disabled value="">파일 선택 · ${files.length}개</option>
        ${files.map(file => html`<option key=${file.path} value=${file.path}>${file.path}</option>`)}
      </select>
      ${selected && (selected.content === null ? html`<p role="status">파일을 읽고 있습니다.</p>`
        : selected.content.ok ? html`<${Preview} file=${selected.file} content=${selected.content.value} />`
        : html`<p><span role="alert">${selected.content.error}</span> <button type="button" onClick=${() => choose(selected.file)}>다시 읽기</button></p>`)}
    `
  }

  return html`
    <button type="button" className="db-key" aria-haspopup="dialog" onClick=${open}>파일 보기</button>
    ${panel && createPortal(html`
      <${DialogOverlay} labelledBy=${title} onClose=${close} overlayClass="db-files-overlay" panelClass="db-files-panel">
        <header>
          <h2 id=${title}>${release.version} 파일</h2>
          <button type="button" onClick=${close}>닫기</button>
        </header>
        ${panel.kind === 'opening' ? html`<p role="status">파일 목록을 읽고 있습니다.</p>`
          : panel.kind === 'failed' ? html`<p><span role="alert">${panel.say}</span> <button type="button" onClick=${open}>다시 읽기</button></p>`
          : browser(panel.files, panel.selected)}
      <//>`, document.body)}
  `
}
