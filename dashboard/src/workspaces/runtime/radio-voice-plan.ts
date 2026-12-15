import { ArrowDown, ArrowUp, Headphones, Plus, Trash2 } from 'lucide-react'
import type { ChangeEvent } from 'react'
import { html } from '../../lib/html'
import {
  canUse, initialRoute, needsChoice, type RadioVoiceModel, type RadioVoiceProfile, type RadioVoiceRoute, type VoiceSection,
} from './radio-voices'

interface Props {
  models: readonly RadioVoiceModel[]
  section: VoiceSection
  speaker: string
  draft: RadioVoiceProfile
  change: (profile: RadioVoiceProfile) => void
  preview: (item: RadioVoiceRoute, model: RadioVoiceModel) => void
  busy: boolean
}

function modelLabel(model: RadioVoiceModel) {
  return model.label + (model.may_charge ? ' · 비용 가능' : '') + (model.available ? '' : ' · 준비 필요')
}

export function RadioVoicePlan({ models, section, speaker, draft, change, preview, busy }: Props) {
  const routes = draft[section] ?? []
  const back = section === 'backchannel_models'
  const canAdd = !back || !!draft.models?.length
  const primaryOnly = !back && routes.length === 1 && !!draft.backchannel_models?.length
  const unused = models.filter(m => !routes.some(r => r.model === m.model))
  function edit(next: RadioVoiceRoute[]) {
    change({ ...draft, [section]: next.length ? next : undefined })
  }
  function move(from: number, to: number) {
    const next = routes.slice()
    const item = next[from]
    if (!item || !next[to]) return
    next.splice(from, 1)
    next.splice(to, 0, item)
    edit(next)
  }
  function choose(modelId: string, index = routes.length) {
    const model = models.find(item => item.model === modelId)
    if (!model) return
    const next = routes.slice()
    next[index] = initialRoute(model, speaker)
    edit(next)
  }
  return html`
    <div className="rv-plan">
      ${!routes.length && html`
        <p className="rv-empty">${back
          ? canAdd ? '본 대사와 같은 순서로 합성합니다. 빠른 목소리를 따로 지정할 수 있습니다.' : '본 대사 모델을 먼저 추가하세요.'
          : '방송국 기본 설정을 사용합니다. 모델을 추가하면 이 화자는 목록 안에서만 합성합니다.'}</p>
      `}
      ${routes.map((entry, index) => {
        const model = models.find(item => item.model === entry.model)
        if (!model) return null
        const required = needsChoice(model, speaker)
        const valid = canUse(entry, model, speaker)
        const label = index ? `대체 ${index}` : '우선'
        return html`
          <div key=${entry.model} className="rv-route" role="group" aria-label=${label + ' 모델'}>
            <span className="rv-order">${index + 1}</span>
            <label>모델
              <select aria-label=${label + ' 모델 선택'} value=${entry.model}
                onChange=${(e: ChangeEvent<HTMLSelectElement>) => choose(e.currentTarget.value, index)}>
                ${models.map(item => html`<option key=${item.model} value=${item.model}
                  disabled=${item.model !== entry.model && !unused.includes(item)}>${item.label}</option>`)}
              </select>
            </label>
            <label>목소리
              <select aria-label=${label + ' 목소리'} value=${entry.voice ?? ''}
                disabled=${!model.voices.length && !entry.voice}
                onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
                  const voice = e.currentTarget.value
                  edit(routes.map((r, i) => i !== index ? r : voice ? { model: entry.model, voice } : { model: entry.model }))
                }}>
                <option value="" disabled=${required}>${required ? '목소리 선택' : '화자 기본값'}</option>
                ${entry.voice && !valid && html`<option disabled value=${entry.voice}>${entry.voice} · 미등록</option>`}
                ${model.voices.map(voice => html`<option key=${voice.id} value=${voice.id}>${voice.label}</option>`)}
              </select>
            </label>
            <div className="rv-tools">
              <button type="button" title="위로" aria-label=${label + ' 위로'} disabled=${index === 0}
                onClick=${() => move(index, index - 1)}><${ArrowUp} size=${15} /></button>
              <button type="button" title="아래로" aria-label=${label + ' 아래로'} disabled=${index === routes.length - 1}
                onClick=${() => move(index, index + 1)}><${ArrowDown} size=${15} /></button>
              <button type="button" title=${primaryOnly ? '맞장구 목록을 먼저 비워 주세요' : '삭제'}
                aria-label=${label + ' 삭제'} disabled=${primaryOnly}
                onClick=${() => edit(routes.filter((_, i) => i !== index))}><${Trash2} size=${15} /></button>
            </div>
            <div className="rv-meta">
              <span className=${model.available && valid ? 'rv-ok' : 'rv-warning'}>
                ${!valid ? '목소리 확인 필요' : !model.available ? '모델 준비 필요' : model.voice_required ? '모델 실행 중' : '설정됨'}
              </span>
              ${model.may_charge && html`<span className="rv-warning">비용 가능</span>`}
              <button type="button" className="rv-listen" disabled=${busy || !valid || !model.available}
                aria-label=${label + ' 미리 듣기'} onClick=${() => preview(entry, model)}>
                <${Headphones} size=${14} />미리 듣기
              </button>
            </div>
          </div>
        `
      })}
      ${primaryOnly && html`<p className="rv-hint">본 대사 목록을 비우려면 맞장구 모델을 먼저 삭제하세요.</p>`}
      ${canAdd && unused.length > 0 && html`
        <label className="rv-add">
          <${Plus} size=${15} />
          <select aria-label="모델 추가" value="" onChange=${(e: ChangeEvent<HTMLSelectElement>) => choose(e.currentTarget.value)}>
            <option value="" disabled>${routes.length ? '대체 모델 추가' : '모델 추가'}</option>
            ${unused.map(model => html`<option key=${model.model} value=${model.model}>${modelLabel(model)}</option>`)}
          </select>
        </label>
      `}
    </div>
  `
}
