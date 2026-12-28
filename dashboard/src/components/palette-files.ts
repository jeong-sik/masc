import { useId, useRef, useState, type ChangeEvent } from 'react'
import { resolveCopy, type BilingualCopy } from '../lib/copy'
import { html } from '../lib/html'
import { parseUniqueJson } from '../lib/json-unique'
import { paletteKey, paletteLabel } from '../lib/local-palettes'
import { PALETTE_EXAMPLES, PALETTE_FILE_BYTES, paletteSchema, type LocalPalette, type PaletteIssue } from '../lib/palette-format'
import { samePaletteFile, type PaletteFile, type PaletteStorageError } from '../lib/palette-storage'
import { PaletteMaker, paletteIssue } from './palette-maker'
import {
  installPalette, paletteStorageAvailable, removePalette, unreadablePalettes, userPrefs, userPrefsSaved,
} from '../lib/user-prefs'

type FileError = PaletteStorageError | 'read' | 'size'
type PaletteError = PaletteIssue | FileError

const ERRORS: Record<FileError, BilingualCopy> = {
  duplicate: { ko: '같은 ID의 저장본이 있습니다. 아래 목록을 확인하거나 파일의 ID를 바꾸세요.', en: 'This ID is in use. Check the saved files below or change the ID in the file.' },
  read: { ko: '파일을 읽을 수 없습니다.', en: 'Cannot read this file.' },
  storage: { ko: '팔레트를 저장하거나 삭제하지 못했습니다. 브라우저의 저장 공간과 권한을 확인하세요.', en: 'Could not change the saved palette. Check browser storage and permissions.' },
  changed: { ko: '다른 탭에서 이 팔레트를 바꿨습니다. 목록을 다시 확인하세요.', en: 'This palette changed in another tab. Check the list again.' },
  size: { ko: `${PALETTE_FILE_BYTES / 1024} KB 이하의 JSON 파일을 선택하세요.`, en: `Choose a JSON file up to ${PALETTE_FILE_BYTES / 1024} KB.` },
}

export function describePaletteError(reason: PaletteError): string {
  switch (reason) {
    case 'read': case 'size': case 'duplicate': case 'changed': case 'storage':
      return resolveCopy(ERRORS[reason])
    default: return paletteIssue(reason)
  }
}

function label(file: PaletteFile): string {
  if ('name' in file) return paletteLabel(file)
  return resolveCopy({ ko: '읽을 수 없는 팔레트', en: 'Unreadable palette' }) + ' · ' + file.id
}

type Feedback =
  | { kind: 'error'; reason: PaletteError }
  | { kind: 'added'; palette: LocalPalette }
  | { kind: 'removed'; id: string }

// A file operation and the active theme can change independently. Render
// the event in the current language only while it still describes the library.
function notice(feedback: Feedback | null, files: readonly PaletteFile[]): string {
  if (feedback?.kind === 'added' && files.some(file => samePaletteFile(file, feedback.palette))) {
    const name = paletteLabel(feedback.palette)
    return resolveCopy({ ko: `‘${name}’ 팔레트를 추가했습니다.`, en: `Added ${name}.` })
  }
  if (feedback?.kind === 'removed' && !files.some(file => file.id === feedback.id)) {
    return resolveCopy({ ko: `‘${feedback.id}’ 저장본을 삭제했습니다.`, en: `Removed ${feedback.id}.` })
  }
  return ''
}

function downloadJson(name: string, text: string): void {
  const url = URL.createObjectURL(new Blob([text], { type: 'application/json' }))
  const link = document.createElement('a')
  link.href = url
  link.download = name
  link.click()
  URL.revokeObjectURL(url)
}

export function downloadPalette(palette: PaletteFile): void {
  if ('original' in palette) downloadJson('masc-unreadable.json', palette.original)
  else downloadJson(`masc-${palette.id}.json`, JSON.stringify(palette, null, 2))
}

export function PaletteFiles() {
  const maker = useId()
  const [creating, setCreating] = useState<boolean | null>(null)
  const [feedback, setFeedback] = useState<Feedback | null>(null)
  const report = (reason: PaletteError) => setFeedback({ kind: 'error', reason })
  const [remove, setRemove] = useState<PaletteFile | null>(null)
  const pending = useRef<File | null>(null)
  const fileInput = useRef<HTMLInputElement>(null)
  const { theme, palettes } = userPrefs.value
  const unreadable = unreadablePalettes.value
  const files = [...palettes, ...unreadable]
  const pick = resolveCopy({ ko: '팔레트 가져오기', en: 'Import palette' })
  function install(raw: unknown, select: boolean) {
    pending.current = null
    setRemove(null)
    const result = installPalette(raw, select)
    if (!result.ok) return report(result.error)
    setFeedback({ kind: 'added', palette: result.value })
  }

  async function read(event: ChangeEvent<HTMLInputElement>) {
    const input = event.currentTarget
    const file = input.files?.[0]
    input.value = ''
    if (!file) return
    const initial = userPrefs.peek().theme
    pending.current = file
    setFeedback(null)
    setRemove(null)
    if (file.size > PALETTE_FILE_BYTES) {
      pending.current = null
      return report('size')
    }
    let contents: string
    try {
      contents = await file.text()
    } catch {
      if (pending.current === file && input.isConnected) {
        pending.current = null
        report('read')
      }
      return
    }
    if (pending.current !== file || !input.isConnected) return
    pending.current = null
    let raw: unknown
    try {
      raw = parseUniqueJson(contents)
    } catch {
      return report('format')
    }
    install(raw, userPrefs.peek().theme === initial)
  }

  const discard = (palette: PaletteFile) => {
    pending.current = null
    const removed = removePalette(palette)
    setRemove(null)
    if (!removed.ok) return report(removed.error)
    setFeedback({ kind: 'removed', id: palette.id })
    fileInput.current?.focus()
  }

  const fileRow = (p: PaletteFile) => {
    const selected = 'name' in p && theme === paletteKey(p)
    return html`
      <div className="dl-files-row" key=${p.id} role="group" aria-label=${label(p)} aria-current=${selected || undefined}>
        <span className="dl-file-name">
          <bdi>${'name' in p ? p.name : label(p)}</bdi>
          ${'name' in p && html`<small dir="ltr" className="ap-muted">${p.id}</small>`}
          ${selected && html`<strong>${resolveCopy({ ko: '선택됨', en: 'Selected' })}</strong>`}
        </span>
        <span className="dl-file-actions">
          <button type="button" className="btn-ghost" onClick=${() => downloadPalette(p)}>
            ${resolveCopy('original' in p ? { ko: '원본 받기', en: 'Download original' } : { ko: '내보내기', en: 'Export' })}
          </button>
          ${remove && samePaletteFile(remove, p) ? html`
            <button type="button" className="btn-ghost" onClick=${() => setRemove(null)}>
              ${resolveCopy({ ko: '취소', en: 'Cancel' })}
            </button>
            <button type="button" className="btn-primary ap-danger-solid" onClick=${() => discard(p)}>
              ${resolveCopy({ ko: '삭제 확인', en: 'Confirm removal' })}
            </button>
          ` : html`
            <button type="button" className="btn-ghost" onClick=${() => setRemove(p)}>
              ${resolveCopy({ ko: '삭제', en: 'Remove' })}
            </button>
          `}
        </span>
      </div>
    `
  }

  return html`
    <details className="dl-files">
      <summary>${resolveCopy({ ko: '내 팔레트', en: 'My palettes' })}</summary>
      <div className="dl-files-row">
        <label>${pick}
          <input type="file" ref=${fileInput} accept=".json,application/json" onChange=${read} />
        </label>
        <button type="button" className="btn-ghost" onClick=${() => downloadPalette(PALETTE_EXAMPLES.dark)}>
          ${resolveCopy({ ko: '예제 받기', en: 'Download example' })}
        </button>
        <button type="button" className="btn-ghost" aria-expanded=${creating ?? false} aria-controls=${maker}
          onClick=${() => setCreating(open => !open)}>
          ${resolveCopy({ ko: '직접 만들기', en: 'Create palette' })}
        </button>
      </div>
      <div id=${maker} hidden=${!creating}>
        ${creating !== null && html`<${PaletteMaker} files=${files}
          onInstall=${(value: LocalPalette) => install(value, true)} onDownload=${downloadPalette}
          onSchema=${() => downloadJson('masc-palette-v1.schema.json', JSON.stringify(paletteSchema(), null, 2))} />`}
      </div>
      <p className="ap-muted">${resolveCopy({
        ko: '직접 만들거나 JSON 파일을 가져오세요. 팔레트는 이 브라우저에만 저장합니다.',
        en: 'Create a palette or import a JSON file. Palettes stay in this browser.',
      })}</p>
      ${feedback?.kind === 'error' && html`<p role="alert" className="ap-error">${describePaletteError(feedback.reason)}</p>`}
      ${!paletteStorageAvailable.value && html`<p role="alert" className="ap-error">${resolveCopy({
        ko: '이 브라우저에서 저장한 팔레트를 읽을 수 없습니다.',
        en: 'Cannot read saved palettes in this browser.',
      })}</p>`}
      ${unreadable.length > 0 && html`<p role="status" className="ap-muted">${resolveCopy({
        ko: `팔레트 ${unreadable.length}개를 읽지 못했습니다. 아래에서 원본을 저장한 뒤 삭제할 수 있습니다.`,
        en: `Could not read ${unreadable.length} palettes. You can download the originals below before removing them.`,
      })}</p>`}
      ${!userPrefsSaved.value && html`<p role="alert" className="ap-error">${resolveCopy({
        ko: '브라우저에 화면 설정을 저장하지 못했습니다. 새로고침하면 선택이 사라집니다.',
        en: 'Could not save your appearance settings. Your selection will be lost on reload.',
      })}</p>`}
      <span className="dl-file-notice" aria-live="polite" aria-atomic="true">${notice(feedback, files)}</span>
      ${files.map(fileRow)}
    </details>
  `
}
