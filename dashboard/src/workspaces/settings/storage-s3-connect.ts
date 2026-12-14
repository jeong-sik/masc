import { useEffect, useState, type ChangeEvent, type FormEvent } from 'react'
import { Database, Plus } from 'lucide-react'
import { sessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import type { S3RegistrationInput } from './storage-grants'

type ProviderChoice = 'CLOUDFLARE_R2' | 'AWS_S3' | 'S3_COMPATIBLE'

const PROVIDER_OPTIONS: ReadonlyArray<{ readonly id: ProviderChoice; readonly label: string }> = [
  { id: 'CLOUDFLARE_R2', label: 'Cloudflare R2' },
  { id: 'AWS_S3', label: 'AWS S3' },
  { id: 'S3_COMPATIBLE', label: 'S3 호환 (HTTPS)' },
]

const VALID_STORAGE_NAME_RE = /^[a-z0-9._-]+$/

function sanitizeStorageName(raw: string): string {
  return raw
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9._-]+/g, '-')
    .replace(/^[._-]+|[._-]+$/g, '')
}

function isValidStorageName(name: string): boolean {
  return name.length > 0 && name !== '.' && name !== '..' && VALID_STORAGE_NAME_RE.test(name)
}

function buildEndpoint(
  provider: ProviderChoice,
  accountId: string,
  region: string,
  customEndpoint: string,
): string {
  if (provider === 'CLOUDFLARE_R2') {
    const clean = accountId.trim().toLowerCase()
    return clean ? `https://${clean}.r2.cloudflarestorage.com` : ''
  }
  if (provider === 'AWS_S3') {
    const clean = region.trim().toLowerCase()
    return clean ? `https://s3.${clean}.amazonaws.com` : ''
  }
  return customEndpoint.trim()
}

export function StorageS3Connect({
  busy,
  blocked,
  onConnect,
}: {
  readonly busy: boolean
  readonly blocked: boolean
  readonly onConnect: (input: S3RegistrationInput) => Promise<boolean>
}) {
  const epoch = sessionEpoch.value
  const [open, setOpen] = useState(false)
  const [provider, setProvider] = useState<ProviderChoice>('CLOUDFLARE_R2')
  const [accountId, setAccountId] = useState('')
  const [region, setRegion] = useState('auto')
  const [customEndpoint, setCustomEndpoint] = useState('')
  const [bucket, setBucket] = useState('')
  const [prefix, setPrefix] = useState('')
  const [storageName, setStorageName] = useState('')
  const [nameTouched, setNameTouched] = useState(false)
  const [pathStyle, setPathStyle] = useState(true)
  const [accessKeyId, setAccessKeyId] = useState('')
  const [secretAccessKey, setSecretAccessKey] = useState('')
  const [localError, setLocalError] = useState<string | null>(null)

  const clearSecrets = () => {
    setAccessKeyId('')
    setSecretAccessKey('')
  }

  const resetForm = () => {
    setOpen(false)
    setProvider('CLOUDFLARE_R2')
    setRegion('auto')
    setPathStyle(true)
    setAccountId('')
    setCustomEndpoint('')
    setBucket('')
    setPrefix('')
    setStorageName('')
    setNameTouched(false)
    setLocalError(null)
    clearSecrets()
  }

  // Clear all form state (including secrets) whenever the browser auth session changes.
  useEffect(() => {
    setOpen(false)
    setProvider('CLOUDFLARE_R2')
    setRegion('auto')
    setPathStyle(true)
    setAccountId('')
    setCustomEndpoint('')
    setBucket('')
    setPrefix('')
    setStorageName('')
    setNameTouched(false)
    setAccessKeyId('')
    setSecretAccessKey('')
    setLocalError(null)
  }, [epoch])

  const selectProvider = (next: ProviderChoice) => {
    if (next !== provider) {
      clearSecrets()
    }
    setProvider(next)
    setLocalError(null)
    if (next === 'CLOUDFLARE_R2') {
      setRegion('auto')
      setPathStyle(true)
    } else if (next === 'AWS_S3') {
      setRegion('ap-northeast-2')
      setPathStyle(false)
    } else {
      setRegion('us-east-1')
      setPathStyle(true)
    }
  }

  const effectiveEndpoint = buildEndpoint(provider, accountId, region, customEndpoint)
  const trimmedBucket = bucket.trim().toLowerCase()
  const trimmedPrefix = prefix.trim()
  const previewPrefix = trimmedPrefix.replace(/^\/+|\/+$/g, '')
  const effectiveName = (nameTouched ? storageName : sanitizeStorageName(trimmedBucket)).trim().toLowerCase()
  const effectiveRegion = provider === 'CLOUDFLARE_R2' ? 'auto' : region.trim().toLowerCase()
  const effectivePathStyle = provider === 'CLOUDFLARE_R2'
    ? true
    : (provider === 'AWS_S3' && trimmedBucket.includes('.') ? true : pathStyle)
  const previewUri = trimmedBucket
    ? `s3://${trimmedBucket}${previewPrefix ? `/${previewPrefix}` : ''}`
    : null

  const bindText = (setter: (value: string) => void) => {
    const update = (e: ChangeEvent<HTMLInputElement>) => setter(e.currentTarget.value)
    return { onInput: update, onChange: update }
  }

  const updateStorageName = (e: ChangeEvent<HTMLInputElement>) => {
    setNameTouched(true)
    setStorageName(e.currentTarget.value)
  }

  const submit = async (event: FormEvent) => {
    event.preventDefault()
    if (blocked) return
    if (!effectiveEndpoint) {
      setLocalError(provider === 'CLOUDFLARE_R2'
        ? 'Cloudflare Account ID를 입력하세요.'
        : provider === 'AWS_S3'
          ? 'AWS 리전을 입력하세요.'
          : 'HTTPS 엔드포인트 URL을 입력하세요.')
      return
    }
    if (!effectiveEndpoint.toLowerCase().startsWith('https://')) {
      setLocalError('HTTPS 엔드포인트만 지원합니다. https://로 시작하는 주소를 입력하세요.')
      return
    }
    if (!effectiveRegion) {
      setLocalError('리전을 입력하세요.')
      return
    }
    if (!trimmedBucket) {
      setLocalError('버킷 이름을 입력하세요.')
      return
    }
    if (trimmedPrefix && (trimmedPrefix.startsWith('/') || trimmedPrefix.endsWith('/'))) {
      setLocalError('접두사 경로는 앞뒤 슬래시(/) 없이 입력하세요.')
      return
    }
    if (!isValidStorageName(effectiveName)) {
      setLocalError('공유 저장소 이름은 영문 소문자, 숫자, 점(.), 밑줄(_), 하이픈(-)만 사용할 수 있습니다.')
      return
    }
    if (!accessKeyId.trim() || !secretAccessKey.trim()) {
      setLocalError('Access Key ID와 Secret Access Key를 모두 입력하세요.')
      return
    }
    setLocalError(null)
    const connected = await onConnect({
      name: effectiveName,
      provider,
      endpoint: effectiveEndpoint,
      region: effectiveRegion,
      bucket: trimmedBucket,
      prefix: trimmedPrefix || null,
      pathStyle: effectivePathStyle,
      accessKeyId: accessKeyId.trim(),
      secretAccessKey: secretAccessKey.trim(),
    })
    if (connected) {
      resetForm()
    }
  }

  return html`
    <section className="storage-quick" aria-label="S3 · Cloudflare R2 버킷 연결">
      <div className="storage-row">
        <div>
          <h3><${Database} size=${16} aria-hidden="true" /> S3 · Cloudflare R2 오브젝트 스토리지</h3>
          <p className="storage-note">
            AWS SigV4로 원격 버킷을 공용 저장소로 등록합니다. 자격 증명은 서버 전용 <code>0600</code> 파일에만 저장되며 Keeper 컨테이너에는 노출되지 않습니다.
          </p>
        </div>
        <button
          type="button"
          className="btn-ghost"
          disabled=${busy}
          aria-expanded=${open}
          onClick=${() => {
            if (open) resetForm()
            else {
              setLocalError(null)
              setOpen(true)
            }
          }}>
          <${Plus} size=${14} aria-hidden="true" />
          ${open ? '닫기' : '버킷 연결 추가'}
        </button>
      </div>
      ${open && html`
        <form className="storage-editor" noValidate onSubmit=${submit} aria-label="S3 버킷 연결 설정">
          <div className="storage-s3-tabs" role="group" aria-label="오브젝트 스토리지 제공자">
            ${PROVIDER_OPTIONS.map(option => html`
              <button
                key=${option.id}
                type="button"
                className=${provider === option.id ? 'btn-primary' : 'btn-ghost'}
                aria-pressed=${provider === option.id}
                disabled=${blocked}
                onClick=${() => selectProvider(option.id)}>
                ${option.label}
              </button>
            `)}
          </div>
          <div className="storage-custom-fields">
            ${provider === 'CLOUDFLARE_R2' && html`
              <label className="storage-field">
                <span>Cloudflare Account ID</span>
                <input
                  type="text"
                  className="ap-input"
                  aria-label="Cloudflare Account ID"
                  placeholder="예: 0123456789abcdef0123456789abcdef"
                  autoComplete="off"
                  disabled=${blocked}
                  value=${accountId}
                  ...${bindText(setAccountId)}
                />
              </label>
            `}
            ${provider === 'S3_COMPATIBLE' && html`
              <label className="storage-field">
                <span>HTTPS 엔드포인트</span>
                <input
                  type="url"
                  className="ap-input"
                  aria-label="HTTPS 엔드포인트"
                  placeholder="https://s3.example.com"
                  autoComplete="off"
                  disabled=${blocked}
                  value=${customEndpoint}
                  ...${bindText(setCustomEndpoint)}
                />
              </label>
            `}
            ${provider !== 'CLOUDFLARE_R2' && html`
              <label className="storage-field">
                <span>리전 (Region)</span>
                <input
                  type="text"
                  className="ap-input"
                  aria-label="리전"
                  placeholder=${provider === 'AWS_S3' ? 'ap-northeast-2' : 'us-east-1'}
                  autoComplete="off"
                  disabled=${blocked}
                  value=${region}
                  ...${bindText(setRegion)}
                />
              </label>
            `}
            <label className="storage-field">
              <span>버킷 이름</span>
              <input
                type="text"
                className="ap-input"
                aria-label="버킷 이름"
                placeholder="예: studio-assets"
                autoComplete="off"
                disabled=${blocked}
                value=${bucket}
                ...${bindText(setBucket)}
              />
            </label>
            <label className="storage-field">
              <span>접두사 경로 (선택)</span>
              <input
                type="text"
                className="ap-input"
                aria-label="접두사 경로 (선택)"
                placeholder="예: masc/team"
                autoComplete="off"
                disabled=${blocked}
                value=${prefix}
                ...${bindText(setPrefix)}
              />
            </label>
            <label className="storage-field">
              <span>공유 저장소 이름</span>
              <input
                type="text"
                className="ap-input"
                aria-label="공유 저장소 이름"
                placeholder="예: r2-studio"
                autoComplete="off"
                disabled=${blocked}
                value=${nameTouched ? storageName : effectiveName}
                onInput=${updateStorageName}
                onChange=${updateStorageName}
              />
            </label>
            <label className="storage-field">
              <span>Access Key ID</span>
              <input
                type="text"
                className="ap-input"
                aria-label="Access Key ID"
                placeholder="액세스 키 ID"
                autoComplete="off"
                disabled=${blocked}
                value=${accessKeyId}
                ...${bindText(setAccessKeyId)}
              />
            </label>
            <label className="storage-field">
              <span>Secret Access Key</span>
              <input
                type="password"
                className="ap-input"
                aria-label="Secret Access Key"
                placeholder="시크릿 액세스 키 (저장 후 다시 표시되지 않음)"
                autoComplete="new-password"
                disabled=${blocked}
                value=${secretAccessKey}
                ...${bindText(setSecretAccessKey)}
              />
            </label>
          </div>
          ${provider !== 'CLOUDFLARE_R2' && html`
            <label className="storage-s3-checkbox">
              <input
                type="checkbox"
                checked=${effectivePathStyle}
                disabled=${blocked || (provider === 'AWS_S3' && trimmedBucket.includes('.'))}
                onChange=${(e: ChangeEvent<HTMLInputElement>) => setPathStyle(e.currentTarget.checked)}
              />
              <span>Path-style 주소 사용 (<code>endpoint/bucket/key</code> · 점(.) 포함 버킷이나 사설 게이트웨이에 필요)</span>
            </label>
          `}
          ${(effectiveEndpoint || previewUri) && html`
            <p className="storage-note">
              연결 대상: <code>${effectiveEndpoint || '—'}</code>
              ${previewUri && html` · <code>${previewUri}</code>`}
              ${` · 리전 ${effectiveRegion || '—'}`}
            </p>
          `}
          ${localError && html`<p role="alert" className="storage-warning">${localError}</p>`}
          <div className="storage-actions">
            <button type="button" className="btn-ghost" disabled=${busy} onClick=${resetForm}>취소</button>
            <button type="submit" className="btn-primary" disabled=${blocked}>
              ${busy ? '연결 확인 중…' : '연결 테스트 및 등록'}
            </button>
          </div>
        </form>
      `}
    </section>
  `
}
