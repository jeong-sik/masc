import { useState, type ChangeEvent, type FormEvent, type ReactNode } from 'react'
import { html } from '../../lib/html'
import { providerLabel, type StoragePreset } from '../shared-storage'
import type { PresetRegistrationInput } from './storage-grants'

const NAME_PATTERN = /^[a-z0-9._-]+$/
const SUBFOLDER_MAX_BYTES = 64
/** Cloud folders the server finds once their desktop app is signed in. */
const DESKTOP_APPS = ['DROPBOX', 'GOOGLE_DRIVE', 'ONEDRIVE'] as const satisfies readonly StoragePreset['provider'][]
const utf8Encoder = new TextEncoder()

export function isValidStorageName(value: string): boolean {
  return value !== '.' && value !== '..' && NAME_PATTERN.test(value)
}

function isValidSubfolder(value: string): boolean {
  if (value.length === 0) return true
  if (utf8Encoder.encode(value).length > SUBFOLDER_MAX_BYTES || value.startsWith('.')) return false
  for (let i = 0; i < value.length; i++) {
    const code = value.charCodeAt(i)
    const ch = value[i]
    if (code < 32 || code === 127 || ch === '/' || ch === '\\' || ch === ':') return false
  }
  return true
}

function placeName(preset: StoragePreset): string {
  const base = providerLabel(preset.provider)
  return preset.accountLabel ? `${base} (${preset.accountLabel})` : base
}

type Place =
  | { readonly kind: 'free' }
  | { readonly kind: 'name-taken' }
  | { readonly kind: 'connected'; readonly name: string }
  | { readonly kind: 'unverified'; readonly name: string }

function placeOf(preset: StoragePreset, verifiedNames: ReadonlySet<string>): Place {
  if (preset.registeredName) {
    return {
      kind: preset.directoryExists && verifiedNames.has(preset.registeredName) ? 'connected' : 'unverified',
      name: preset.registeredName,
    }
  }
  return { kind: preset.defaultNameTaken ? 'name-taken' : 'free' }
}

interface PlaceFormProps {
  readonly preset: StoragePreset
  readonly initialName: string
  /** The folder itself is connected already, so only a folder in it is new. */
  readonly subfolderOnly: boolean
  readonly busy: boolean
  readonly blocked: boolean
  readonly connecting: boolean
  readonly onConnect: (input: PresetRegistrationInput) => Promise<boolean>
  readonly onClose: () => void
}

function PlaceForm({ preset, initialName, subfolderOnly, busy, blocked, connecting, onConnect, onClose }: PlaceFormProps) {
  const [name, setName] = useState(initialName)
  const [subfolder, setSubfolder] = useState('')
  const trimmedName = name.trim()
  const trimmedSubfolder = subfolder.trim()
  const nameValid = isValidStorageName(trimmedName)
  const subfolderValid = isValidSubfolder(trimmedSubfolder)
  const ready = !blocked && nameValid && subfolderValid && !(subfolderOnly && trimmedSubfolder === '')
  const subfolderLabel = subfolderOnly ? '하위 폴더' : '하위 폴더 (선택)'
  const path = trimmedSubfolder ? `${preset.targetPath}/${trimmedSubfolder}` : preset.targetPath
  const text = (setter: (value: string) => void) => {
    const update = (event: ChangeEvent<HTMLInputElement>) => setter(event.currentTarget.value)
    return { onInput: update, onChange: update }
  }
  const submit = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (!ready) return
    const saved = await onConnect({
      presetId: preset.presetId,
      name: trimmedName,
      subfolder: trimmedSubfolder || undefined,
      expectedPath: path,
    })
    if (saved) onClose()
  }
  return html`
    <form className="storage-editor" onSubmit=${submit} aria-label=${`${placeName(preset)} 이름과 하위 폴더`}>
      <div className="storage-custom-fields">
        <label className="storage-field">
          <span>이름</span>
          <input type="text" className="ap-input" aria-label="이름" placeholder="예: studio" disabled=${blocked}
            value=${name} aria-invalid=${name.length > 0 && !nameValid} ...${text(setName)} />
          <small>영문 소문자, 숫자, 점(.), 밑줄(_), 하이픈(-)</small>
        </label>
        <label className="storage-field">
          <span>${subfolderLabel}</span>
          <input type="text" className="ap-input" aria-label=${subfolderLabel} placeholder="예: renders, 작업실" disabled=${blocked}
            value=${subfolder} aria-invalid=${trimmedSubfolder.length > 0 && !subfolderValid} ...${text(setSubfolder)} />
          <small>${subfolderValid
            ? `${subfolderOnly ? '' : '비우면 이 폴더를 그대로 연결합니다. '}적은 폴더가 없으면 새로 만듭니다.`
            : `점(.)으로 시작하거나 / \\ : 가 들어간 이름, ${SUBFOLDER_MAX_BYTES}바이트가 넘는 이름은 쓸 수 없습니다.`}</small>
        </label>
      </div>
      ${!(subfolderOnly && trimmedSubfolder === '') && html`<p className="storage-note">연결할 경로: <code dir="auto">${path}</code></p>`}
      <div className="storage-actions">
        <button type="button" className="btn-ghost" disabled=${busy} onClick=${onClose}>취소</button>
        <button type="submit" className="btn-primary" disabled=${!ready}>
          ${connecting ? '연결 중…' : '폴더 연결'}
        </button>
      </div>
    </form>
  `
}

interface FolderPlacesProps {
  readonly presets: readonly StoragePreset[]
  /** The server's list is in: a place missing from it is not there. */
  readonly listed: boolean
  readonly verifiedNames: ReadonlySet<string>
  readonly busy: boolean
  readonly blocked: boolean
  readonly connectingId: string | null
  readonly onConnect: (input: PresetRegistrationInput) => Promise<boolean>
  /** A form opens: what an earlier press came to is no longer the news. */
  readonly onOpen: () => void
  /** What the last press in this row came to. */
  readonly resultOf: (presetId: string) => ReactNode
}

/** One row for each place on the server's computer that a shared folder can be made in. */
export function FolderPlaces({ presets, listed, verifiedNames, busy, blocked, connectingId, onConnect, onOpen, resultOf }: FolderPlacesProps) {
  const [openId, setOpenId] = useState<string | null>(null)
  const missingApps = listed ? DESKTOP_APPS.filter(app => !presets.some(preset => preset.provider === app)) : []
  return html`
    ${presets.map(preset => {
      const place = placeOf(preset, verifiedNames)
      const name = placeName(preset)
      const open = openId === preset.presetId
      const connecting = connectingId === preset.presetId
      const formButton = (text: string) => html`
        <button type="button" className="btn-ghost" disabled=${blocked} aria-expanded=${open}
          aria-label=${`${name} ${text}`}
          onClick=${() => {
            if (!open) onOpen()
            setOpenId(open ? null : preset.presetId)
          }}>${text}</button>
      `
      return html`
        <li key=${preset.presetId} className="storage-place" data-preset-id=${preset.presetId}>
          <div className="storage-row">
            <div className="storage-place-name">
              <strong>${providerLabel(preset.provider)}</strong>
              ${preset.accountLabel && html`<span className="storage-permission">${preset.accountLabel}</span>`}
              ${place.kind === 'connected' && html`<span className="storage-verified">「${place.name}」로 연결됨</span>`}
              ${place.kind === 'unverified' && html`<span className="storage-warning">경로 확인 필요 · ${place.name}</span>`}
              ${place.kind === 'name-taken' && html`<span className="storage-note">${preset.defaultName} 이름은 다른 폴더가 씁니다</span>`}
              ${place.kind !== 'connected' && html`<code className="storage-path" dir="auto">${preset.targetPath}</code>`}
            </div>
            <span className="storage-actions">
              ${place.kind === 'connected' && formButton('하위 폴더 연결')}
              ${place.kind === 'name-taken' && formButton('다른 이름으로 연결')}
              ${place.kind === 'free' && html`
                ${formButton('이름 정해서 연결')}
                ${!open && html`<button type="button" className="btn-primary" disabled=${blocked} aria-label=${`${name} 연결`}
                  onClick=${() => {
                    // Account discovery order can change the default before the write.
                    void onConnect({ presetId: preset.presetId, name: preset.defaultName, expectedPath: preset.targetPath })
                  }}>${connecting ? '연결 중…' : '연결'}</button>`}
              `}
            </span>
          </div>
          ${place.kind === 'unverified' && html`<p className="storage-note">드라이브나 앱을 다시 연결하고 새로고침하세요.</p>`}
          ${open && place.kind !== 'unverified' && html`
            <${PlaceForm} preset=${preset} initialName=${place.kind === 'free' ? preset.defaultName : ''}
              subfolderOnly=${place.kind === 'connected'}
              busy=${busy} blocked=${blocked} connecting=${connecting}
              onConnect=${onConnect} onClose=${() => setOpenId(null)} />
          `}
          ${resultOf(preset.presetId)}
        </li>
      `
    })}
    ${missingApps.length > 0 && html`
      <li className="storage-place">
        <div className="storage-place-name">
          <strong>${missingApps.map(providerLabel).join(' · ')}</strong>
          <p className="storage-note">
            MASC 서버가 도는 컴퓨터에 데스크톱 앱을 설치하고 로그인하면 여기에 나타납니다.${missingApps.includes('GOOGLE_DRIVE') ? ' Linux에는 Google Drive 앱이 없습니다.' : ''}
          </p>
        </div>
      </li>
    `}
  `
}
