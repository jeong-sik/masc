/** Account → 프로필 · 화면: how the dashboard looks in this browser. A choice applies at once, and the
 *  sample on top shows it. */

import type { ReactElement, SyntheticEvent } from 'react'
import { SegmentedControl } from '../../components/primitives/segmented-control'
import { DENSITY_NAME, THEME_NAME } from '../../lib/appearance-names'
import { html } from '../../lib/html'
import {
  CHAT_MEASURE_MAP,
  DENSITY_SCALE_MAP,
  THEME_PRESETS,
  USER_PREFS_LIMITS,
  resetAppearancePrefs,
  updateUserPrefs,
  userPrefs,
  type AccentId,
  type ThemePreset,
  type UserPrefs,
} from '../../lib/user-prefs'
import { PrefRow } from './pref-row'

const THEME_SWATCH: Readonly<Record<ThemePreset, { readonly bg: string; readonly bar: string; readonly accent: string }>> = {
  system: {
    bg: 'linear-gradient(135deg, oklch(0.180 0.020 253) 50%, oklch(0.968 0.007 75) 50%)',
    bar: 'oklch(0.60 0.01 75)',
    accent: 'oklch(0.77 0.135 74)',
  },
  dark: { bg: 'oklch(0.180 0.020 253)', bar: 'oklch(0.955 0.010 248)', accent: 'oklch(0.77 0.135 74)' },
  midnight: { bg: 'oklch(0.070 0.004 260)', bar: 'oklch(0.94 0.006 250)', accent: 'oklch(0.74 0.125 242)' },
  ash: { bg: 'oklch(0.195 0.009 245)', bar: 'oklch(0.92 0.008 240)', accent: 'oklch(0.75 0.135 155)' },
  light: { bg: 'oklch(0.968 0.007 75)', bar: 'oklch(0.22 0.010 70)', accent: 'oklch(0.435 0.125 74)' },
  'paper-sepia': { bg: 'oklch(0.955 0.020 82)', bar: 'oklch(0.24 0.024 62)', accent: 'oklch(0.47 0.145 74)' },
}

const ACCENTS: readonly { readonly id: AccentId; readonly name: string; readonly color: string }[] = [
  { id: 'brass', name: '주황', color: 'oklch(0.770 0.135 74)' },
  { id: 'steel', name: '파랑', color: 'oklch(0.740 0.125 242)' },
  { id: 'jade', name: '초록', color: 'oklch(0.750 0.135 155)' },
  { id: 'rose', name: '분홍', color: 'oklch(0.735 0.145 14)' },
  { id: 'iris', name: '보라', color: 'oklch(0.735 0.140 292)' },
]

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

type ChoiceKey = 'uiFont' | 'codeFont' | 'density' | 'chatLayout' | 'chatMeasure' | 'contrast' | 'reduceMotion' | 'language'

function ChoiceRow<K extends ChoiceKey>({ name, pref, value, names }: {
  readonly name: string
  readonly pref: K
  readonly value: UserPrefs[K]
  readonly names: Readonly<Record<UserPrefs[K], string>>
}): ReactElement {
  return html`
    <${PrefRow} name=${name}>
      <${SegmentedControl}
        ariaLabel=${name}
        value=${value}
        onChange=${(next: UserPrefs[K]) => updateUserPrefs({ [pref]: next })}
        options=${Object.entries(names).map(([id, label]) => ({ value: id, label }))}
      />
    <//>
  `
}

export function AppearancePanel(): ReactElement {
  const prefs = userPrefs.value
  return html`
    <section className="ap-card" data-testid="account-appearance" aria-labelledby="account-appearance-title">
      <header className="ap-card-head">
        <div>
          <h2 id="account-appearance-title" className="ap-card-title">이 브라우저의 화면</h2>
          <p className="ap-card-sub">고르면 바로 바뀝니다. 다른 브라우저에는 적용되지 않습니다.</p>
        </div>
        <button type="button" className="btn-ghost" onClick=${() => resetAppearancePrefs()}>화면을 처음 값으로</button>
      </header>

      <div
        className="up-preview-card"
        role="img"
        aria-label="지금 고른 화면의 견본"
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
            <div className="up-preview-author"><span>keeper</span><span className="mono up-preview-ts">방금 전</span></div>
            <p className="up-preview-text">대화는 이 크기와 간격으로 보입니다.</p>
            <pre className="up-preview-code"><code>git diff --stat</code></pre>
          </div>
        </div>
      </div>

      <div className="up-rows">
        <${PrefRow} name="색상 테마" wide=${true}>
          <div className="up-theme-grid" role="group" aria-label="색상 테마">
            ${THEME_PRESETS.map((theme) => {
              const swatch = THEME_SWATCH[theme]
              return html`
                <button
                  key=${theme}
                  type="button"
                  className="up-theme-swatch"
                  data-theme-option=${theme}
                  aria-pressed=${prefs.theme === theme}
                  onClick=${() => updateUserPrefs({ theme })}
                >
                  <span className="up-swatch-preview" style=${{ background: swatch.bg }} aria-hidden="true">
                    <span className="up-swatch-bar" style=${{ background: swatch.bar }} />
                    <span className="up-swatch-bar up-swatch-bar--short" style=${{ background: swatch.accent }} />
                  </span>
                  <span className="up-swatch-label">${THEME_NAME[theme]}</span>
                </button>
              `
            })}
          </div>
        <//>
        <${PrefRow} name="강조색">
          <div className="up-accent-row" role="group" aria-label="강조색">
            ${ACCENTS.map((accent) => html`
              <button
                key=${accent.id}
                type="button"
                className="btn-ghost btn-sm"
                data-accent-option=${accent.id}
                aria-pressed=${prefs.accent === accent.id}
                onClick=${() => updateUserPrefs({ accent: accent.id })}
              >
                <span className="up-accent-dot" style=${{ background: accent.color }} aria-hidden="true" />
                <span>${accent.name}</span>
              </button>
            `)}
          </div>
        <//>
        <${ChoiceRow} name="대비" pref="contrast" value=${prefs.contrast} names=${{ auto: '시스템 설정대로', normal: '보통', high: '높게' }} />

        <${SliderRow} name="전체 크기" pref="uiScale" value=${prefs.uiScale} shown=${`${Math.round(prefs.uiScale * 100)}%`} />
        <${SliderRow} name="대화 글자 크기" pref="chatFontSize" value=${prefs.chatFontSize} shown=${`${prefs.chatFontSize}px`} />
        <${SliderRow} name="코드 글자 크기" pref="codeFontSize" value=${prefs.codeFontSize} shown=${`${prefs.codeFontSize}px`} />
        <${ChoiceRow} name="화면 글꼴" pref="uiFont" value=${prefs.uiFont} names=${{ system: '고딕', mono: '고정폭', serif: '명조' }} />
        <${ChoiceRow} name="코드 글꼴" pref="codeFont" value=${prefs.codeFont} names=${{ mono: '고정폭', sans: '고딕' }} />

        <${ChoiceRow} name="화면 간격" pref="density" value=${prefs.density} names=${DENSITY_NAME} />
        <${ChoiceRow} name="대화 간격" pref="chatLayout" value=${prefs.chatLayout} names=${{ compact: '좁게', cozy: '보통' }} />
        <${ChoiceRow} name="대화 폭" pref="chatMeasure" value=${prefs.chatMeasure} names=${{ standard: '보통', wide: '넓게' }} />

        <${ChoiceRow} name="움직임 줄이기" pref="reduceMotion" value=${prefs.reduceMotion} names=${{ system: '시스템 설정대로', on: '켜기', off: '끄기' }} />
        <${ChoiceRow} name="언어" pref="language" value=${prefs.language} names=${{ ko: '한국어', en: 'English' }} />
      </div>
    </section>
  `
}
