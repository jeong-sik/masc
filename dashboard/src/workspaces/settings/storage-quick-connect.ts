import { useState, type ChangeEvent, type FormEvent } from 'react'
import { Cloud, FolderPlus, HardDrive } from 'lucide-react'
import { html } from '../../lib/html'
import { isCloudProvider, providerLabel, type StoragePreset } from '../shared-storage'
import type { PresetRegistrationInput } from './storage-grants'

const NAME_PATTERN = /^[a-z0-9._-]+$/
const utf8Encoder = new TextEncoder()

function isValidStorageName(value: string): boolean {
  return value.length > 0 && value !== '.' && value !== '..' && NAME_PATTERN.test(value)
}

function isValidSubfolder(value: string): boolean {
  if (value.length === 0) return true
  if (utf8Encoder.encode(value).length > 64 || value.startsWith('.') || value !== value.trim()) {
    return false
  }
  for (let i = 0; i < value.length; i++) {
    const code = value.charCodeAt(i)
    const ch = value[i]
    if (code < 32 || code === 127 || ch === '/' || ch === '\\' || ch === ':') return false
  }
  return true
}

function presetAccessibleName(preset: StoragePreset): string {
  const base = providerLabel(preset.provider)
  return preset.accountLabel ? `${base} (${preset.accountLabel})` : base
}

interface QuickConnectProps {
  readonly presets: readonly StoragePreset[]
  readonly verifiedNames: ReadonlySet<string>
  readonly busy: boolean
  readonly blocked: boolean
  readonly connectingId: string | null
  readonly onConnect: (input: PresetRegistrationInput) => Promise<boolean>
}

export function StorageQuickConnect({ presets, verifiedNames, busy, blocked, connectingId, onConnect }: QuickConnectProps) {
  const [customOpen, setCustomOpen] = useState(false)
  const [presetId, setPresetId] = useState('')
  const [name, setName] = useState('')
  const [subfolder, setSubfolder] = useState('')

  if (!presets.length) return null

  const defaultPreset = presets[0]
  // Never silently rebind a vanished selection to another location/account.
  const selectedPreset = presetId === '' ? defaultPreset : (presets.find(p => p.presetId === presetId) ?? null)
  const trimmedName = name.trim()
  const trimmedSubfolder = subfolder.trim()
  const nameValid = isValidStorageName(trimmedName)
  const subfolderValid = isValidSubfolder(trimmedSubfolder)
  const hasCloud = presets.some(p => isCloudProvider(p.provider))

  const openCustomFor = (preset: StoragePreset) => {
    setPresetId(preset.presetId)
    setName(preset.registeredName || preset.defaultNameTaken ? '' : preset.defaultName)
    setSubfolder('')
    setCustomOpen(true)
  }

  const quickConnect = (preset: StoragePreset) => {
    if (blocked) return
    void onConnect({
      presetId: preset.presetId,
      // Account discovery order can change the default before the write.
      name: preset.defaultName,
      expectedPath: preset.targetPath,
    })
  }

  const previewPath = selectedPreset
    ? `${selectedPreset.targetPath}${trimmedSubfolder ? `/${trimmedSubfolder}` : ''}`
    : null

  const submitCustom = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (blocked || !selectedPreset || !previewPath || !nameValid || !subfolderValid) return
    const saved = await onConnect({
      presetId: selectedPreset.presetId,
      name: trimmedName,
      subfolder: trimmedSubfolder || undefined,
      expectedPath: previewPath,
    })
    if (saved) {
      setCustomOpen(false)
      setName('')
      setSubfolder('')
    }
  }

  return html`
    <section className="storage-quick" aria-label="원터치 폴더 연결">
      <div className="storage-row">
        <div>
          <h3>원터치 폴더 연결</h3>
          <p className="storage-note">클릭 한 번으로 전용 폴더를 만들고 MASC에 연결합니다. 연결 후 아래에서 Keeper·Add-on 권한을 지정하세요.</p>
        </div>
        ${!customOpen && defaultPreset && html`
          <button type="button" className="btn-ghost" disabled=${blocked}
            onClick=${() => openCustomFor(defaultPreset)}>
            <${FolderPlus} size=${14} aria-hidden="true" />
            이름·하위 폴더 직접 지정
          </button>
        `}
      </div>
      <div className="storage-preset-grid">
        ${presets.map(preset => {
          const cloud = isCloudProvider(preset.provider)
          const busyHere = connectingId === preset.presetId
          const unverified = preset.registeredName
            && (!preset.directoryExists || !verifiedNames.has(preset.registeredName))
          const canOneTouch = !preset.registeredName && !preset.defaultNameTaken
          return html`
            <div key=${preset.presetId} className="storage-preset-card" data-preset-id=${preset.presetId}>
              <div className="storage-preset-head">
                <span className="storage-preset-title">
                  <${cloud ? Cloud : HardDrive} size=${16} aria-hidden="true" />
                  <strong>${providerLabel(preset.provider)}</strong>
                  ${preset.accountLabel && html`<span className="storage-permission">${preset.accountLabel}</span>`}
                </span>
                ${preset.registeredName
                  ? unverified
                    ? html`<span className="storage-warning">경로 확인 필요 · ${preset.registeredName}</span>`
                    : html`<span className="storage-verified">연결됨 · ${preset.registeredName}</span>`
                  : preset.defaultNameTaken
                    ? html`<span className="storage-warning">이름(${preset.defaultName}) 사용 중</span>`
                    : html`<span className="storage-permission">${preset.directoryExists ? '기존 폴더' : '자동 생성'}</span>`}
              </div>
              <code className="storage-path" dir="auto">${preset.targetPath}</code>
              <div className="storage-preset-foot">
                <span className="storage-note">기본 이름: <code>${preset.defaultName}</code></span>
                ${unverified
                  ? html`<span className="storage-note">저장소를 다시 연결하고 새로고침하세요.</span>`
                  : canOneTouch
                  ? html`
                    <button type="button" className="btn-primary" disabled=${blocked}
                      aria-label=${`${presetAccessibleName(preset)} 바로 연결`}
                      onClick=${() => quickConnect(preset)}>
                      ${busyHere ? '연결 중…' : '바로 연결'}
                    </button>
                  `
                  : html`
                    <button type="button" className="btn-ghost" disabled=${blocked}
                      onClick=${() => openCustomFor(preset)}>
                      ${preset.registeredName ? '하위 폴더 추가' : '다른 이름으로 연결'}
                    </button>
                  `}
              </div>
            </div>
          `
        })}
      </div>
      ${!hasCloud && html`
        <p className="storage-note">Dropbox · Google Drive · OneDrive 데스크톱 앱이나 소유자 쓰기 권한이 있는 외장 드라이브가 연결되면 이곳에 자동으로 나타납니다.</p>
      `}
      ${customOpen && html`
        <form className="storage-editor" onSubmit=${submitCustom} aria-label="직접 폴더 연결">
          <div className="storage-row">
            <strong>이름·하위 폴더 직접 지정</strong>
          </div>
          ${!selectedPreset && html`
            <p role="alert" className="storage-warning">선택한 연결 위치가 더 이상 서버에 없습니다. 다른 위치를 선택하거나 취소하세요.</p>
          `}
          <div className="storage-custom-fields">
            <label className="storage-field">
              <span>연결 위치</span>
              <select className="ap-input" aria-label="연결 위치" disabled=${blocked}
                value=${selectedPreset ? selectedPreset.presetId : ''}
                onChange=${(e: ChangeEvent<HTMLSelectElement>) => setPresetId(e.currentTarget.value)}>
                ${!selectedPreset && html`<option value="">연결 위치 선택</option>`}
                ${presets.map(preset => html`
                  <option key=${preset.presetId} value=${preset.presetId}>
                    ${presetAccessibleName(preset)}
                  </option>
                `)}
              </select>
            </label>
            <label className="storage-field">
              <span>공유 폴더 이름</span>
              <input type="text" className="ap-input" aria-label="공유 폴더 이름"
                placeholder="예: studio" disabled=${blocked}
                value=${name}
                aria-invalid=${name.length > 0 && !nameValid}
                onInput=${(e: ChangeEvent<HTMLInputElement>) => setName(e.currentTarget.value)}
                onChange=${(e: ChangeEvent<HTMLInputElement>) => setName(e.currentTarget.value)} />
              <small>영문 소문자, 숫자, 점(.), 밑줄(_), 하이픈(-)</small>
            </label>
            <label className="storage-field">
              <span>하위 폴더 (선택)</span>
              <input type="text" className="ap-input" aria-label="하위 폴더 (선택)"
                placeholder="비우면 기본 폴더 연결 (예: renders, 작업실)" disabled=${blocked}
                value=${subfolder}
                aria-invalid=${trimmedSubfolder.length > 0 && !subfolderValid}
                onInput=${(e: ChangeEvent<HTMLInputElement>) => setSubfolder(e.currentTarget.value)}
                onChange=${(e: ChangeEvent<HTMLInputElement>) => setSubfolder(e.currentTarget.value)} />
              <small>최대 64바이트 · 지정한 하위 폴더가 없으면 안전하게 새로 만듭니다.</small>
            </label>
          </div>
          ${previewPath && html`<p className="storage-note">연결 경로: <code dir="auto">${previewPath}</code></p>`}
          <div className="storage-actions">
            <button type="button" className="btn-ghost" disabled=${busy}
              onClick=${() => setCustomOpen(false)}>취소</button>
            <button type="submit" className="btn-primary"
              disabled=${blocked || !selectedPreset || !nameValid || !subfolderValid}>
              ${connectingId ? '연결 중…' : '폴더 연결'}
            </button>
          </div>
        </form>
      `}
    </section>
  `
}
