import { useId, useState, type ChangeEvent } from 'react'
import { html } from '../../lib/html'
import { isRecord } from '../../lib/type-guards'
import type { BindingStringChange } from './addon-inputs'
import type { LaneAddonInstanceRow } from './lane-addons-types'
import { QUIZ_PACKAGE } from './study-install'

const key = 'repository_file_versions'
export type FileVersions = 'all' | 'last_read'

export function fileVersionLabel(value: FileVersions) {
  return value === 'all' ? '모든 버전' : '마지막으로 읽은 버전만'
}

// An installation can still be using an older manifest. Its revision is
// opaque, so consult the actual schema before offering to edit the file.
export function offersFileVersions(pkg: LaneAddonInstanceRow['package']): boolean {
  if (pkg?.id !== QUIZ_PACKAGE) return false
  const schema = pkg.binding_schema
  if (!isRecord(schema) || !isRecord(schema.properties)) return false
  const field = schema.properties[key]
  return isRecord(field) && field.type === 'string' && Array.isArray(field.enum)
    && field.enum.includes('all') && field.enum.includes('last_read')
}

function version(value: unknown): FileVersions | null {
  return value === 'all' || value === 'last_read' ? value : null
}

export function installationVersions(binding: unknown): FileVersions | null {
  if (!isRecord(binding) || !Array.isArray(binding.records)
    || !binding.records.some(record => isRecord(record) && record.kind === 'repository')) return null
  return Object.hasOwn(binding, key) ? version(binding[key]) : 'all'
}

// Sessions without a reported setting also include direct reviews. Never
// reconstruct a historical choice from today's installation.
export function roundVersions(fields: Record<string, unknown>): { fileVersions?: FileVersions } {
  const value = version(fields[key])
  return value === null ? {} : { fileVersions: value }
}

export function StudyFileChoice({ saved, active, locked, revision, onSave }: {
  saved: FileVersions
  active: FileVersions | null
  locked: boolean
  revision: string
  onSave: (change: BindingStringChange, revision: string) => Promise<boolean>
}) {
  const [choice, setChoice] = useState(saved)
  const help = useId()
  return html`
    <section className="study-files" aria-label="노트 정리 설정">
      <div className="study-line">
        <label>노트에 담을 저장소 파일
          <select value=${choice} disabled=${locked} aria-describedby=${help}
            onChange=${(event: ChangeEvent<HTMLSelectElement>) => {
              const next = version(event.currentTarget.value)
              if (next !== null) setChoice(next)
            }}>
            <option value="all">${fileVersionLabel('all')}</option>
            <option value="last_read">${fileVersionLabel('last_read')}</option>
          </select>
        </label>
        <button type="button" className="btn-ghost" disabled=${locked || choice === saved}
          onClick=${() => void onSave({ kind: 'set_binding_string', key, value: choice }, revision)}>파일 버전 저장</button>
      </div>
      <p id=${help}>한 회차에 같은 출처의 같은 파일을 여러 번 읽을 때 적용됩니다.${' '}
        ${choice === 'all' ? '변경 과정도 노트에 담을 수 있습니다.' : '중간 버전에만 있는 내용은 새 근거에서 빠집니다.'}${' '}
        이미 받은 문제와 복습 노트는 그대로입니다.</p>
      <p role="status">저장한 설정 · ${fileVersionLabel(saved)}
        ${choice !== saved && html`<strong>저장 전</strong>`}
        ${active !== null && active !== saved && html`<br />현재 적용 · ${fileVersionLabel(active)}. 서버가 설정을 읽은 뒤 시작하는 회차부터 바뀝니다.`}
      </p>
    </section>
  `
}
