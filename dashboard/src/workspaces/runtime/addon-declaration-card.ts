/**
 * Runtime → Add-ons: the declaration file of the picked module. An admin
 * reads it, edits it, saves it, and switches the module on or off; the
 * server guards both routes with CanAdmin and validates every text it is sent.
 *
 * A save names the revision the text was read at. When the file changed in
 * between, the server refuses the save and the draft stays as typed: reading
 * the file again is the reader's own step, because it replaces the draft.
 */

import { html } from 'htm/preact'
import { useState } from 'preact/hooks'
import { apiGet, apiMutate, currentSessionEpoch, isEpochCurrent } from '../../core'
import { pushShellToast } from '../../shell/shell-state'
import {
  decodeDeclarationDocument,
  decodeDeclarationReceipt,
  enabledOf,
  withEnabled,
  type DeclarationDocument,
  type DeclarationReceipt,
} from './addon-declaration'

const DECLARATION_PATH = '/api/v1/lane-addons/declaration'
const REVISION_SHOWN = 12
const MIN_ROWS = 8
const MAX_ROWS = 28

export interface AddonDeclarationCardProps {
  readonly sourcePath: string
  /** The declaration's `enabled` as the server last applied it. A saved file is applied on the server's next pass. */
  readonly enabled: boolean
  /** What a card of this module last saved the file's `enabled` as, while the server has yet to read that file; else null. */
  readonly written: boolean | null
  /** Tells what a save wrote; null when the saved text does not say it in a form this reads. */
  readonly onWritten: (enabled: boolean | null) => void
  /** Asks for the list again after a save. That read may still come before the pass that applies the file. */
  readonly onSaved: () => void
}

interface Notice {
  readonly tone: 'err' | 'ok'
  readonly text: string
}

function savedText(receipt: DeclarationReceipt): string {
  const written = receipt.state === 'unchanged'
    ? '파일이 이미 같은 내용이에요.'
    : '저장했어요. 서버가 설정을 다시 읽으면 반영돼요.'
  return receipt.unconfirmed === null ? written : `${written} 디스크에 남았는지는 확인하지 못했어요: ${receipt.unconfirmed}`
}

export function AddonDeclarationCard(props: AddonDeclarationCardProps) {
  /** The file the draft was started from; its revision is what a save names. */
  const [read, setRead] = useState<DeclarationDocument | null>(null)
  const [draft, setDraft] = useState('')
  const [open, setOpen] = useState(false)
  const [busy, setBusy] = useState(false)
  const [notice, setNotice] = useState<Notice | null>(null)
  const { written } = props
  const awaitsServer = written !== null && written !== props.enabled
  // The switch follows the file as last written from here, not a list that has yet to hear of it.
  const enabledNow = written ?? props.enabled
  const dirty = open && read !== null && draft !== read.sourceText

  const fetchDocument = async (): Promise<DeclarationDocument | null> => {
    const startEpoch = currentSessionEpoch()
    const res = await apiGet<DeclarationDocument>(`${DECLARATION_PATH}?source_path=${encodeURIComponent(props.sourcePath)}`, {
      decode: (raw) => decodeDeclarationDocument(raw, `GET ${DECLARATION_PATH}`),
    })
    if (!isEpochCurrent(startEpoch)) return null
    if (res.ok) return res.value
    if (res.error.kind !== 'aborted' && res.error.kind !== 'epoch_stale') {
      setNotice({ tone: 'err', text: `선언 읽기 실패: ${res.error.message}` })
    }
    return null
  }

  const show = (document: DeclarationDocument) => {
    setRead(document)
    setDraft(document.sourceText)
    setOpen(true)
  }

  const save = async (from: DeclarationDocument, sourceText: string) => {
    const startEpoch = currentSessionEpoch()
    const res = await apiMutate<DeclarationReceipt>('POST', DECLARATION_PATH, {
      mode: 'save', file_name: from.fileName, source_text: sourceText, expected_source_revision: from.sourceRevision,
    }, { decode: decodeDeclarationReceipt })
    if (!isEpochCurrent(startEpoch)) return
    if (!res.ok) {
      const changedElsewhere = res.error.kind === 'conflict_cas'
        ? ' 파일이 그사이 바뀌었어요. 다시 읽으면 여기서 고친 글은 사라져요.'
        : ''
      setNotice({ tone: 'err', text: `선언 저장 실패: ${res.error.message}${changedElsewhere}` })
      return
    }
    setRead(res.value.document)
    setDraft(res.value.document.sourceText)
    const saved = enabledOf(res.value.document.sourceText)
    props.onWritten(saved.ok ? saved.value : null)
    setNotice({ tone: 'ok', text: savedText(res.value) })
    pushShellToast(`${res.value.document.fileName} ${res.value.state === 'unchanged' ? '변경 없음' : '저장'}`, 'success')
    props.onSaved()
  }

  const during = async (work: () => Promise<void>) => {
    setBusy(true)
    setNotice(null)
    try {
      await work()
    } finally {
      setBusy(false)
    }
  }

  const openEditor = () => during(async () => {
    const document = await fetchDocument()
    if (document !== null) show(document)
  })

  /** The switch reads the file as it is now, so it never writes over a text this card has not seen. */
  const switchPower = () => during(async () => {
    const document = await fetchDocument()
    if (document === null) return
    const next = withEnabled(document.sourceText, !enabledNow)
    if (next.ok) {
      await save(document, next.value)
      return
    }
    show(document)
    setNotice({ tone: 'err', text: `enabled 를 대신 바꾸지 못했어요(${next.error}). 아래 글에서 직접 고쳐 주세요.` })
  })

  const rows = Math.min(MAX_ROWS, Math.max(MIN_ROWS, draft.split('\n').length + 1))
  return html`
    <section class="wka-card rack-declaration" aria-label="선언 파일" data-testid="addon-declaration">
      <div class="wka-h" style=${{ flexWrap: 'wrap' }}>
        <h3>선언 파일</h3>
        <div style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-1)' }}>
          <button type="button" class="btn-ghost" data-testid="addon-declaration-power" disabled=${busy || dirty}
            title=${dirty ? '고친 글을 먼저 저장하거나 닫아 주세요.' : undefined}
            onClick=${() => void switchPower()}>${enabledNow ? '끄기' : '켜기'}</button>
          ${open
            ? html`<button type="button" class="btn-ghost" disabled=${busy} onClick=${() => { setOpen(false); setNotice(null) }}>닫기</button>`
            : html`<button type="button" class="btn-ghost" disabled=${busy} onClick=${() => void openEditor()}>열기</button>`}
        </div>
      </div>
      ${notice !== null && html`
        <div class=${notice.tone === 'err' ? 'ap-error' : 'dtable-absent'} role=${notice.tone === 'err' ? 'alert' : 'status'}>${notice.text}</div>
      `}
      ${awaitsServer && html`
        <div class="dtable-absent" data-testid="addon-declaration-awaits-server">
          파일은 ${written ? '켜짐' : '꺼짐'}으로 저장됐고, 서버는 아직 ${props.enabled ? '켜짐' : '꺼짐'}으로 알고 있어요. 서버가 설정을 다시 읽으면 바뀌어요.
        </div>
      `}
      ${open && read !== null && html`
        <textarea class="rack-declaration-text mono" aria-label="선언 TOML" spellcheck=${false} rows=${rows}
          value=${draft} onInput=${(event: Event) => setDraft((event.currentTarget as HTMLTextAreaElement).value)}></textarea>
        ${read.messages.map((message, idx) => html`<div key=${idx} class="rack-reason">${message}</div>`)}
        <div class="rack-declaration-foot">
          <span class="mono">${read.fileName} · ${read.sourceRevision.slice(0, REVISION_SHOWN)}</span>
          <span style=${{ display: 'flex', gap: 'var(--sp-1)' }}>
            <button type="button" class="btn-ghost" disabled=${busy} onClick=${() => void openEditor()}>다시 읽기</button>
            <button type="button" class="btn-primary" disabled=${busy || !dirty} onClick=${() => void during(() => save(read, draft))}>저장</button>
          </span>
        </div>
      `}
    </section>
  `
}
