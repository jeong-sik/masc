import { BookOpen, ChevronDown } from 'lucide-react'
import { AppearanceOptions, AppearancePicker, type PickerControls } from '../../../components/appearance-picker'
import { NAV_SUBTAB_COPY, resolveCopy } from '../../../lib/copy'
import { html } from '../../../lib/html'
import { PICTURE_IDS, PICTURE_NAMES, type PictureId } from '../../../lib/picture-names'
import { contrastHidesArtwork } from '../../../lib/user-prefs'
import './binding.css'

export function BindingPicker({ selected, onSelect }: {
  selected: PictureId | null; onSelect: (id: PictureId | null) => void
}) {
  const title = '헌법 장정'
  const name = selected ? resolveCopy(PICTURE_NAMES[selected]) : '대시보드 테마'
  function options({ selectedRef, onChoose }: PickerControls) {
    const hidden = contrastHidesArtwork.value
    function option(id: PictureId | null) {
      const active = selected === id
      return html`<button type="button" key=${id ?? 'default'} className="up-theme-swatch"
        ref=${active ? selectedRef : undefined} data-theme-option=${id ?? ''} aria-pressed=${active}
        onClick=${() => {
          if (!active) onSelect(id)
          onChoose()
        }}>
        ${id && !hidden && html`<span className="cb-jacket" aria-hidden="true">
          <span>${resolveCopy(NAV_SUBTAB_COPY.constitution)}</span>
        </span>`}
        <span className="up-swatch-label">${id ? resolveCopy(PICTURE_NAMES[id]) : '대시보드 테마 따르기'}
          ${active && html`<span aria-hidden="true" className="dl-check">✓</span>`}
        </span>
      </button>`
    }
    return html`<${AppearanceOptions} label=${title}>
      <div className="cb-binding-intro">
        ${option(null)}
        <span>${hidden ? '고대비에서는 고른 그림이 보이지 않습니다.' : '이 책에만 적용됩니다. 링크를 열면 같은 장정으로 펼쳐집니다.'}</span>
      </div>
      <div className="cb-bindings">${PICTURE_IDS.map(option)}</div>
    <//>`
  }
  return html`<${AppearancePicker} className="cb-binding-picker" title=${title}
    label=${`${title} · ${name}`} options=${options}>
    <${BookOpen} size=${16} aria-hidden="true" />${selected ? `장정 · ${name}` : '헌법 장정'}
    <${ChevronDown} size=${14} aria-hidden="true" />
  <//>`
}
