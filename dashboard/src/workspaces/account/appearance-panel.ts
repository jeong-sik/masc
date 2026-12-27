/** Account → 프로필 · 화면: how the dashboard looks in this browser. A choice applies at once, and the
 *  sample on top shows it. */

import type { ReactElement, SyntheticEvent } from 'react'
import { SegmentedControl } from '../../components/primitives/segmented-control'
import { ThemeChoices } from '../../components/theme-choices'
import { PaletteFiles } from '../../components/palette-files'
import { ACCENT_NAME, DENSITY_NAME, THEME_LABEL, scalePercent } from '../../lib/appearance-names'
import { resolveCopy, type BilingualCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import {
  ACCENT_IDS,
  CHAT_MEASURE_MAP,
  DENSITY_SCALE_MAP,
  USER_PREFS_LIMITS,
  activeTheme,
  contrastHidesArtwork,
  resetAppearancePrefs,
  updateUserPrefs,
  userPrefs,
  type UserPrefs,
} from '../../lib/user-prefs'
import { PrefRow } from './pref-row'

type SliderKey = 'uiScale' | 'chatFontSize' | 'codeFontSize'

function SliderRow({ name, pref, value, shown }: {
  readonly name: string
  readonly pref: SliderKey
  readonly value: number
  readonly shown: string
}): ReactElement {
  const { min, max, step } = USER_PREFS_LIMITS[pref]
  return html`
    <${PrefRow} name=${name}>
      <input
        type="range"
        className="up-range"
        aria-label=${name}
        aria-valuetext=${shown}
        min=${min}
        max=${max}
        step=${step}
        value=${value}
        onInput=${(e: SyntheticEvent<HTMLInputElement>) => updateUserPrefs({ [pref]: Number(e.currentTarget.value) })}
      />
      <span className="up-slider-value tnum" data-pref-value=${pref}>${shown}</span>
    <//>
  `
}

const system = { ko: '시스템 설정대로', en: 'System' }
const sans = { ko: '고딕', en: 'Sans' }
const mono = { ko: '고정폭', en: 'Mono' }

type ChoiceKey = 'uiFont' | 'codeFont' | 'density' | 'chatLayout' | 'chatMeasure' | 'contrast' | 'reduceMotion' | 'language'

interface Choice<K extends ChoiceKey> {
  readonly name: BilingualCopy
  readonly options: Readonly<Record<UserPrefs[K], BilingualCopy>>
}

const choices: { readonly [K in ChoiceKey]: Choice<K> } = {
  contrast: {
    name: { ko: '대비', en: 'Contrast' },
    options: { auto: system, normal: { ko: '보통', en: 'Normal' }, high: { ko: '높게', en: 'High' } },
  },
  uiFont: {
    name: { ko: '화면 글꼴', en: 'Interface font' },
    options: { system: sans, mono, serif: { ko: '명조', en: 'Serif' } },
  },
  codeFont: { name: { ko: '코드 글꼴', en: 'Code font' }, options: { mono, sans } },
  density: { name: { ko: '화면 간격', en: 'Spacing' }, options: DENSITY_NAME },
  chatLayout: {
    name: { ko: '대화 간격', en: 'Message spacing' },
    options: { compact: { ko: '좁게', en: 'Compact' }, cozy: { ko: '보통', en: 'Cozy' } },
  },
  chatMeasure: {
    name: { ko: '대화 폭', en: 'Message width' },
    options: { standard: { ko: '보통', en: 'Standard' }, wide: { ko: '넓게', en: 'Wide' } },
  },
  reduceMotion: {
    name: { ko: '움직임 줄이기', en: 'Reduce motion' },
    options: { system, on: { ko: '켜기', en: 'On' }, off: { ko: '끄기', en: 'Off' } },
  },
  language: {
    name: { ko: '언어', en: 'Language' },
    options: { ko: { ko: '한국어', en: '한국어' }, en: { ko: 'English', en: 'English' } },
  },
}

function ChoiceRow<K extends ChoiceKey>({ pref }: { readonly pref: K }): ReactElement {
  const { name: title, options }: Choice<K> = choices[pref]
  const name = resolveCopy(title)
  const values = Object.keys(options) as UserPrefs[K][]
  return html`
    <${PrefRow} name=${name}>
      <${SegmentedControl}
        className="up-choices"
        ariaLabel=${name}
        value=${userPrefs.value[pref]}
        onChange=${(next: UserPrefs[K]) => updateUserPrefs({ [pref]: next })}
        options=${values.map(id => ({ value: id, label: resolveCopy(options[id]) }))}
      />
    <//>
  `
}

export function AppearancePanel(): ReactElement {
  const prefs = userPrefs.value
  const accentLabel = resolveCopy({ ko: '강조색', en: 'Accent colour' })
  const showColours = !contrastHidesArtwork.value
  const scheme = activeTheme.value
  return html`
    <section className="ap-card" data-testid="account-appearance" aria-labelledby="account-appearance-title">
      <header className="ap-card-head">
        <div>
          <h2 id="account-appearance-title" className="ap-card-title">${resolveCopy({ ko: '이 브라우저의 화면', en: 'Appearance' })}</h2>
          <p className="ap-card-sub">${resolveCopy({
            ko: '고르면 바로 바뀝니다. 다른 브라우저에는 적용되지 않습니다.',
            en: 'Changes apply immediately in this browser.',
          })}</p>
        </div>
        <button type="button" className="btn-ghost" onClick=${() => resetAppearancePrefs()}>
          ${resolveCopy({ ko: '화면을 처음 값으로', en: 'Reset appearance' })}
        </button>
      </header>

      <div
        className="up-preview-card"
        role="img"
        aria-label=${resolveCopy({ ko: '지금 고른 화면의 견본', en: 'Preview of your current settings' })}
        style=${{
          '--ui-scale': String(prefs.uiScale),
          '--chat-font-size': `${prefs.chatFontSize}px`,
          '--code-font-size': `${prefs.codeFontSize}px`,
          '--density-scale': String(DENSITY_SCALE_MAP[prefs.density]),
          '--chat-measure': CHAT_MEASURE_MAP[prefs.chatMeasure],
        }}
      >
        <div className="up-preview-msg" data-layout=${prefs.chatLayout}>
          <div className="up-preview-avatar">K</div>
          <div className="up-preview-body">
            <div className="up-preview-author"><span>keeper</span><span className="mono up-preview-ts">${resolveCopy({ ko: '방금 전', en: 'Just now' })}</span></div>
            <p className="up-preview-text">${resolveCopy({
              ko: '대화는 이 크기와 간격으로 보입니다.',
              en: 'This is how messages look with this text size and spacing.',
            })}</p>
            <pre className="up-preview-code"><code>git diff --stat</code></pre>
          </div>
        </div>
      </div>

      <div className="up-rows">
        <${PrefRow} name=${resolveCopy(THEME_LABEL)} wide=${true}>
          <${ThemeChoices} />
          <${PaletteFiles} />
        <//>
        <${PrefRow} name=${accentLabel}>
          <div className="up-accent-row" role="group" aria-label=${accentLabel}>
            ${ACCENT_IDS.map(id => html`
              <button
                key=${id}
                type="button"
                className="btn-ghost btn-sm"
                data-accent-option=${id}
                aria-pressed=${prefs.accent === id}
                onClick=${() => updateUserPrefs({ accent: id })}
              >
                ${showColours && html`
                  <span className="up-accent-dot" data-sample-scheme=${scheme} data-sample-accent=${id} aria-hidden="true" />
                `}
                <span className="up-accent-name">${resolveCopy(ACCENT_NAME[id])}</span>
              </button>
            `)}
          </div>
        <//>
        <${ChoiceRow} pref="contrast" />
        <${SliderRow} name=${resolveCopy({ ko: '전체 크기', en: 'Interface size' })}
          pref="uiScale" value=${prefs.uiScale} shown=${scalePercent(prefs.uiScale)} />
        <${SliderRow} name=${resolveCopy({ ko: '대화 글자 크기', en: 'Message text size' })}
          pref="chatFontSize" value=${prefs.chatFontSize} shown=${`${prefs.chatFontSize}px`} />
        <${SliderRow} name=${resolveCopy({ ko: '코드 글자 크기', en: 'Code text size' })}
          pref="codeFontSize" value=${prefs.codeFontSize} shown=${`${prefs.codeFontSize}px`} />
        <${ChoiceRow} pref="uiFont" />
        <${ChoiceRow} pref="codeFont" />
        <${ChoiceRow} pref="density" />
        <${ChoiceRow} pref="chatLayout" />
        <${ChoiceRow} pref="chatMeasure" />
        <${ChoiceRow} pref="reduceMotion" />
        <${ChoiceRow} pref="language" />
      </div>
    </section>
  `
}
