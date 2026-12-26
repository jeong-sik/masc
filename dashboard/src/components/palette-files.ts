import { useRef, useState, type ChangeEvent } from 'react'
import { resolveCopy, type BilingualCopy } from '../lib/copy'
import { html } from '../lib/html'
import type { LocalPalette, PaletteError } from '../lib/local-palettes'
import { samePaletteFile, type PaletteFile } from '../lib/palette-storage'
import {
  installPalette, paletteStorageAvailable, removePalette, unreadablePalettes, userPrefs, userPrefsSaved,
} from '../lib/user-prefs'

const EXAMPLE: LocalPalette = {
  id: 'lagoon', name: '산호초', base: 'glass', background: '#071d22', panel: '#0d3036',
  text: '#e5fff7', accent: '#7cf6e7', action: '#ffc98a',
}

const ERRORS: Record<PaletteError, BilingualCopy> = {
  format: { ko: '예제 파일의 항목과 여섯 자리 색상 코드(#RRGGBB)를 확인하세요.', en: 'Check the example fields and use six-digit hex colours (#RRGGBB).' },
  contrast: { ko: '글자와 강조색이 배경이나 패널에 묻힙니다. 밝기 차이와 바탕 테마를 확인하세요.', en: 'Check the base theme and the contrast on both surfaces.' },
  duplicate: { ko: '같은 ID의 저장본이 있습니다. 아래 목록을 확인하거나 파일의 ID를 바꾸세요.', en: 'This ID is in use. Check the saved files below or change the ID in the file.' },
  read: { ko: '파일을 읽을 수 없습니다.', en: 'Cannot read this file.' },
  storage: { ko: '팔레트를 저장하거나 삭제하지 못했습니다. 브라우저의 저장 공간과 권한을 확인하세요.', en: 'Could not change the saved palette. Check browser storage and permissions.' },
  changed: { ko: '다른 탭에서 이 팔레트를 바꿨습니다. 목록을 다시 확인하세요.', en: 'This palette changed in another tab. Check the list again.' },
  size: { ko: '16 KB 이하의 JSON 파일을 선택하세요.', en: 'Choose a JSON file up to 16 KB.' },
}

// The schema carries only a name, an identifier and six short strings. Limit
// the file before decoding it so choosing a large attachment cannot block UI.
const MAX_FILE_BYTES = 16 * 1024

function label(file: PaletteFile): string {
  if ('name' in file) return file.name
  return resolveCopy({ ko: '읽을 수 없는 팔레트', en: 'Unreadable palette' }) + ' · ' + file.id
}

function download(palette: PaletteFile): void {
  const text = 'original' in palette ? palette.original : JSON.stringify(palette, null, 2)
  const url = URL.createObjectURL(new Blob([text], { type: 'application/json' }))
  const link = document.createElement('a')
  link.href = url
  link.download = 'original' in palette ? 'masc-unreadable.json' : `masc-${palette.id}.json`
  link.click()
  URL.revokeObjectURL(url)
}

export function PaletteFiles() {
  const [problem, setProblem] = useState<PaletteError | null>(null)
  const [remove, setRemove] = useState<PaletteFile | null>(null)
  const [notice, setNotice] = useState('')
  const pending = useRef<File | null>(null)
  const fileInput = useRef<HTMLInputElement>(null)
  const palettes = userPrefs.value.palettes
  const unreadable = unreadablePalettes.value
  const pick = resolveCopy({ ko: '팔레트 가져오기', en: 'Import palette' })
  async function read(event: ChangeEvent<HTMLInputElement>) {
    const input = event.currentTarget
    const file = input.files?.[0]
    input.value = ''
    if (!file) return
    const initial = userPrefs.peek().theme
    pending.current = file
    setProblem(null)
    setNotice('')
    setRemove(null)
    if (file.size > MAX_FILE_BYTES) {
      pending.current = null
      return setProblem('size')
    }
    let contents: string
    try {
      contents = await file.text()
    } catch {
      if (pending.current === file && input.isConnected) {
        pending.current = null
        setProblem('read')
      }
      return
    }
    if (pending.current !== file || !input.isConnected) return
    pending.current = null
    let raw: unknown
    try {
      raw = JSON.parse(contents)
    } catch {
      return setProblem('format')
    }
    const select = userPrefs.peek().theme === initial
    const result = installPalette(raw, select)
    if (!result.ok) return setProblem(result.error)
    const name = result.value.name
    setNotice(select
      ? resolveCopy({ ko: `${name} 팔레트를 골랐습니다.`, en: `Selected ${name}.` })
      : resolveCopy({ ko: `${name} 팔레트를 추가하고 지금 고른 테마를 유지했습니다.`, en: `Added ${name} and kept your current theme.` }))
  }

  const discard = (palette: PaletteFile) => {
    pending.current = null
    const removed = removePalette(palette)
    setRemove(null)
    if (!removed.ok) {
      setNotice('')
      setProblem(removed.error)
      return
    }
    setProblem(null)
    setNotice(resolveCopy({ ko: `‘${label(palette)}’ 저장본을 삭제했습니다.`, en: `Removed ${label(palette)}.` }))
    fileInput.current?.focus()
  }

  return html`
    <details className="dl-files">
      <summary>${resolveCopy({ ko: '내 팔레트', en: 'My palettes' })}</summary>
      <div className="dl-files-row">
        <label>${pick}
          <input type="file" ref=${fileInput} accept=".json,application/json" onChange=${read} />
        </label>
        <button type="button" className="btn-ghost" onClick=${() => download(EXAMPLE)}>
          ${resolveCopy({ ko: '예제 받기', en: 'Download example' })}
        </button>
      </div>
      <p className="ap-muted">${resolveCopy({
        ko: '예제 JSON의 이름과 색을 바꿔 불러오세요. 이 브라우저에만 저장합니다.',
        en: 'Edit the name and colours in the example JSON. Palettes stay in this browser.',
      })}</p>
      ${problem && html`<p role="alert" className="ap-error">${resolveCopy(ERRORS[problem])}</p>`}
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
      <span aria-live="polite">${notice}</span>
      ${[...palettes, ...unreadable].map(p => html`
        <div className="dl-files-row" key=${p.id} role="group" aria-label=${label(p)}>
          <span className="dl-file-name">
            <bdi>${label(p)}</bdi>
            ${'name' in p && html`<small className="ap-muted">${p.id}</small>`}
          </span>
          <button type="button" className="btn-ghost" onClick=${() => download(p)}>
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
        </div>
      `)}
    </details>
  `
}
