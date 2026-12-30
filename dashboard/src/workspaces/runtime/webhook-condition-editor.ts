import { useLayoutEffect, useRef, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { isComparison, type ConditionDraft } from './webhook-condition'
import './webhook-condition-editor.css'

interface Props {
  readonly rows: readonly ConditionDraft[]
  readonly disabled: boolean
  readonly onChange: (rows: readonly ConditionDraft[]) => void
}

function valueField(comparison: ConditionDraft['comparison']) {
  switch (comparison) {
    case 'exact': return { label: '비교할 문자열', example: '비우면 빈 문자열' }
    case 'json-string': return { label: 'JSON 문자열', example: '"paid\\r\\n"' }
    case 'one-of': return { label: '문자열 목록 (JSON 배열)', example: '["opened", "reopened"]' }
    case 'boolean': return { label: '참 또는 거짓', example: '' }
    case 'gt':
    case 'gte':
    case 'lt':
    case 'lte': return { label: '기준 정수', example: '50000' }
  }
}

/** An empty editor is the explicit choice to let all deliveries through. */
export function WebhookConditionEditor({ rows, disabled, onChange }: Props) {
  const root = useRef<HTMLElement>(null)
  const addButton = useRef<HTMLButtonElement>(null)
  const focusAt = useRef<number | null>(null)
  useLayoutEffect(() => {
    const index = focusAt.current
    if (index === null) return
    focusAt.current = null
    const path = root.current?.querySelectorAll<HTMLTextAreaElement>('[data-condition-path]')[index]
    const target = path ?? addButton.current
    target?.focus()
  }, [rows])
  const add = () => {
    focusAt.current = rows.length
    onChange([...rows, { pointer: '', comparison: 'exact', value: '' }])
  }
  const remove = (index: number) => {
    focusAt.current = index
    onChange(rows.filter((_, i) => i !== index))
  }
  const change = (index: number, patch: Partial<ConditionDraft>) =>
    onChange(rows.map((row, i) => i === index ? { ...row, ...patch } : row))
  return html`
    <section ref=${root} className="rack-wh-conditions" aria-label="전달 조건">
      <div className="rack-wh-form-head">
        <strong>전달 조건</strong>
        <button ref=${addButton} type="button" className="btn-ghost" disabled=${disabled} onClick=${add}>조건 추가</button>
      </div>
      <div className="rack-wh-key-note" aria-live="polite">
        ${rows.length === 0
          ? '조건 없이 받은 알림을 모두 전달합니다.'
          : '모든 조건이 맞을 때만 전달합니다. 맞지 않아도 수신 기록은 남습니다.'}
        ${rows.map((row, index) => row.comparison === 'exact' && row.value.endsWith('\n')
          ? html`<div key=${index}>전달 조건 ${index + 1}은 문자열 끝의 줄바꿈까지 비교합니다.</div>`
          : null)}
      </div>
      ${rows.map((row, index) => {
        const field = valueField(row.comparison)
        return html`
          <fieldset key=${index} className="rack-wh-form-grid rack-wh-condition" disabled=${disabled}
            aria-label=${`전달 조건 ${index + 1}`}>
            <label>
              <span>본문 경로</span>
              <textarea className="mono" data-condition-path rows="1" spellCheck=${false}
                placeholder="/amount" value=${row.pointer}
                onInput=${(e: SyntheticEvent<HTMLTextAreaElement>) => change(index, { pointer: e.currentTarget.value })} />
            </label>
            <label>
              <span>비교 방법</span>
              <select value=${row.comparison} onChange=${(e: SyntheticEvent<HTMLSelectElement>) => {
                const comparison = e.currentTarget.value
                if (isComparison(comparison)) {
                  const reset = comparison === 'boolean' || row.comparison === 'boolean'
                  change(index, reset ? { comparison, value: '' } : { comparison })
                }
              }}>
                <option value="exact">문자열 일치</option>
                <option value="json-string">문자열 일치 (JSON 표기)</option>
                <option value="one-of">목록 중 하나와 일치</option>
                <option value="boolean">불리언 일치</option>
                <option value="gt">정수 초과 (${'>'})</option>
                <option value="gte">정수 이상 (≥)</option>
                <option value="lt">정수 미만 (${'<'})</option>
                <option value="lte">정수 이하 (≤)</option>
              </select>
            </label>
            <label>
              <span>${field.label}</span>
              ${row.comparison === 'boolean'
                ? html`<select value=${row.value}
                    onChange=${(e: SyntheticEvent<HTMLSelectElement>) => change(index, { value: e.currentTarget.value })}>
                    <option value="" disabled>선택하세요</option>
                    <option value="true">참 (true)</option>
                    <option value="false">거짓 (false)</option>
                  </select>`
                : html`<textarea className="mono" rows=${row.comparison === 'one-of' ? 3 : 1}
                    spellCheck=${false} value=${row.value} placeholder=${field.example}
                    onInput=${(e: SyntheticEvent<HTMLTextAreaElement>) => change(index, { value: e.currentTarget.value })} />`}
            </label>
            <button type="button" className="btn-ghost rack-wh-danger"
              aria-label=${`전달 조건 ${index + 1} 삭제`} onClick=${() => remove(index)}>삭제</button>
          </fieldset>
        `
      })}
    </section>
  `
}
