/**
 * Hybrid Representative Head tile (`LaneHeadTile`) & shared `종류 · 대표 헤드 설정`
 * popover (`LaneHeadPopover`) used across both `Lanes -> 목록` and `Lanes -> 패치베이`.
 *
 * - Built-in `.webp` covers are Vite static imports (`img-src 'self' data:;` compliant,
 *   zero runtime `fetch()` requests).
 * - Safe same-origin root-relative asset paths fall back automatically to the geometric
 *   TE/Braun SVG signature crest on `onError`.
 * - Zero JSX (React 19 + `htm` tagged templates), zero nested `<button>` elements.
 */

import { html } from '../../lib/html'
import { useState, type MouseEvent as ReactMouseEvent } from 'react'
import coverGoalCampaign from '../../assets/lanes/cover-goal-campaign.webp'
import coverItStudio from '../../assets/lanes/cover-it-studio.webp'
import coverMusicStudio from '../../assets/lanes/cover-music-studio.webp'
import coverPublishingHouse from '../../assets/lanes/cover-publishing-house.webp'
import {
  hashLaneSeed,
  isBuiltInCoverSlug,
  LANE_ARCHETYPE_META,
  LANE_ARCHETYPES,
  LANE_TOPIC_LABELS,
  normalizeLaneCover,
  type BuiltInCoverSlug,
  type LaneArchetype,
  type LaneTopicDomain,
} from './lane-identity'
import './lane-head.css'

export interface BuiltInCoverOption {
  readonly slug: BuiltInCoverSlug
  readonly label: string
  readonly subtitle: string
  readonly src: string
}

export const BUILT_IN_LANE_COVERS: readonly BuiltInCoverOption[] = [
  {
    slug: 'it-studio',
    label: 'IT 개발·배포',
    subtitle: '코드·리뷰·릴리스',
    src: coverItStudio,
  },
  {
    slug: 'publishing-house',
    label: '출판·교열',
    subtitle: '원고·교정·조판',
    src: coverPublishingHouse,
  },
  {
    slug: 'music-studio',
    label: '음악 제작',
    subtitle: '스템·믹싱·마스터',
    src: coverMusicStudio,
  },
  {
    slug: 'goal-campaign',
    label: '목표 캠페인',
    subtitle: '목표·마일스톤',
    src: coverGoalCampaign,
  },
] as const

const COVER_SRC_BY_SLUG: Readonly<Record<BuiltInCoverSlug, string>> = {
  'it-studio': coverItStudio,
  'publishing-house': coverPublishingHouse,
  'music-studio': coverMusicStudio,
  'goal-campaign': coverGoalCampaign,
}

export function resolveLaneCoverSrc(cover: string | null | undefined): string | null {
  const normalized = normalizeLaneCover(cover)
  if (normalized === null) return null
  if (isBuiltInCoverSlug(normalized)) return COVER_SRC_BY_SLUG[normalized]
  if (normalized.startsWith('/')) return normalized
  return null
}

export type LaneHeadSize =
  | 'flagship'
  | 'standard'
  | 'slim'
  | 'pb-flagship'
  | 'pb-standard'
  | 'pb-slim'
  | 'thumb'

export interface LaneHeadTileProps {
  readonly archetype: LaneArchetype
  readonly topic: LaneTopicDomain
  readonly seed: string
  readonly cover?: string | null
  readonly size: LaneHeadSize
  readonly live?: boolean
  readonly tone?: 'info' | 'bad' | 'warn' | 'idle'
  readonly alt?: string
  readonly className?: string
}

function renderArchetypeFrame(archetype: LaneArchetype, wide: boolean) {
  if (wide) {
    switch (archetype) {
      case 'goal':
        return html`
          <g className="lh-frame">
            <circle cx="44" cy="30" r="23" fill="none" stroke="currentColor" strokeWidth="1.4" opacity="0.28" />
            <circle cx="44" cy="30" r="16" fill="none" stroke="var(--lh-accent)" strokeWidth="1.6" opacity="0.55" />
            <line x1="12" y1="30" x2="23" y2="30" stroke="currentColor" strokeWidth="1.2" opacity="0.32" />
            <line x1="65" y1="30" x2="76" y2="30" stroke="currentColor" strokeWidth="1.2" opacity="0.32" />
            <line x1="44" y1="4" x2="44" y2="11" stroke="currentColor" strokeWidth="1.2" opacity="0.32" />
            <line x1="44" y1="49" x2="44" y2="56" stroke="currentColor" strokeWidth="1.2" opacity="0.32" />
          </g>
        `
      case 'pipeline':
        return html`
          <g className="lh-frame">
            <line x1="12" y1="30" x2="72" y2="30" stroke="var(--lh-accent)" strokeWidth="1.8" opacity="0.48" />
            <rect x="11" y="21" width="12" height="18" rx="3" fill="none" stroke="currentColor" strokeWidth="1.4" opacity="0.4" />
            <rect x="61" y="21" width="12" height="18" rx="3" fill="none" stroke="currentColor" strokeWidth="1.4" opacity="0.4" />
            <rect x="27" y="12" width="30" height="36" rx="6" fill="var(--lh-well)" stroke="var(--lh-accent)" strokeWidth="1.6" opacity="0.88" />
          </g>
        `
      case 'watch':
        return html`
          <g className="lh-frame">
            <path d="M 18 46 A 28 28 0 0 1 66 46" fill="none" stroke="currentColor" strokeWidth="1.4" opacity="0.3" />
            <path d="M 25 46 A 20 20 0 0 1 59 46" fill="none" stroke="var(--lh-accent)" strokeWidth="1.6" opacity="0.55" />
            <line x1="42" y1="46" x2="57" y2="21" stroke="var(--lh-accent)" strokeWidth="1.6" strokeLinecap="round" opacity="0.7" />
            <line x1="14" y1="46" x2="70" y2="46" stroke="currentColor" strokeWidth="1.2" opacity="0.28" />
          </g>
        `
      case 'solo':
        return html`
          <g className="lh-frame">
            <polygon points="22,10 62,10 70,18 70,50 14,50 14,18" fill="none" stroke="currentColor" strokeWidth="1.4" opacity="0.35" />
            <circle cx="21" cy="17" r="2.2" fill="var(--lh-accent)" opacity="0.85" />
            <line x1="14" y1="43" x2="70" y2="43" stroke="currentColor" strokeWidth="1" opacity="0.22" />
          </g>
        `
    }
  }

  // Square 48×48 viewBox for standard / slim / pb-standard / pb-slim
  switch (archetype) {
    case 'goal':
      return html`
        <g className="lh-frame">
          <circle cx="24" cy="24" r="19" fill="none" stroke="currentColor" strokeWidth="1.6" opacity="0.28" />
          <circle cx="24" cy="24" r="13.5" fill="none" stroke="var(--lh-accent)" strokeWidth="1.8" opacity="0.58" />
          <line x1="3" y1="24" x2="8" y2="24" stroke="currentColor" strokeWidth="1.4" opacity="0.35" />
          <line x1="40" y1="24" x2="45" y2="24" stroke="currentColor" strokeWidth="1.4" opacity="0.35" />
        </g>
      `
    case 'pipeline':
      return html`
        <g className="lh-frame">
          <line x1="4" y1="24" x2="44" y2="24" stroke="var(--lh-accent)" strokeWidth="2" opacity="0.5" />
          <circle cx="7" cy="24" r="2.6" fill="var(--lh-accent)" opacity="0.8" />
          <circle cx="41" cy="24" r="2.6" fill="var(--lh-accent)" opacity="0.8" />
          <rect x="12" y="10" width="24" height="28" rx="5" fill="var(--lh-well)" stroke="var(--lh-accent)" strokeWidth="1.7" />
        </g>
      `
    case 'watch':
      return html`
        <g className="lh-frame">
          <path d="M 7 35 A 18 18 0 0 1 41 35" fill="none" stroke="currentColor" strokeWidth="1.6" opacity="0.3" />
          <path d="M 12 35 A 13 13 0 0 1 36 35" fill="none" stroke="var(--lh-accent)" strokeWidth="1.8" opacity="0.6" />
          <line x1="24" y1="35" x2="34" y2="16" stroke="var(--lh-accent)" strokeWidth="1.8" strokeLinecap="round" opacity="0.72" />
          <line x1="6" y1="35" x2="42" y2="35" stroke="currentColor" strokeWidth="1.4" opacity="0.3" />
        </g>
      `
    case 'solo':
      return html`
        <g className="lh-frame">
          <polygon points="12,7 36,7 41,12 41,41 7,41 7,12" fill="none" stroke="currentColor" strokeWidth="1.6" opacity="0.36" />
          <circle cx="13" cy="13" r="2.1" fill="var(--lh-accent)" opacity="0.9" />
        </g>
      `
  }
}

function renderTopicMotif(topic: LaneTopicDomain, cx: number, cy: number) {
  switch (topic) {
    case 'code':
      return html`
        <g className="lh-motif" transform=${`translate(${cx - 10}, ${cy - 8})`}>
          <path d="M 6 3 L 1.5 8 L 6 13" fill="none" stroke="currentColor" strokeWidth="2.1" strokeLinecap="round" strokeLinejoin="round" />
          <path d="M 14 3 L 18.5 8 L 14 13" fill="none" stroke="currentColor" strokeWidth="2.1" strokeLinecap="round" strokeLinejoin="round" />
          <circle cx="10" cy="8" r="2.3" fill="var(--lh-accent)" />
        </g>
      `
    case 'editorial':
      return html`
        <g className="lh-motif" transform=${`translate(${cx - 10}, ${cy - 8})`}>
          <rect x="2" y="2" width="16" height="12" rx="1.5" fill="none" stroke="currentColor" strokeWidth="1.8" />
          <line x1="10" y1="2" x2="10" y2="14" stroke="currentColor" strokeWidth="1.5" />
          <line x1="4.8" y1="6" x2="7.6" y2="6" stroke="var(--lh-accent)" strokeWidth="1.8" strokeLinecap="round" />
          <line x1="4.8" y1="10" x2="7.6" y2="10" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" opacity="0.7" />
          <line x1="12.4" y1="6" x2="15.2" y2="6" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" opacity="0.7" />
          <line x1="12.4" y1="10" x2="15.2" y2="10" stroke="var(--lh-accent)" strokeWidth="1.8" strokeLinecap="round" />
        </g>
      `
    case 'media':
      return html`
        <g className="lh-motif" transform=${`translate(${cx - 10}, ${cy - 8})`}>
          <rect x="1.5" y="6" width="2.6" height="6" rx="1.3" fill="currentColor" opacity="0.78" />
          <rect x="5.5" y="3" width="2.6" height="10" rx="1.3" fill="var(--lh-accent)" />
          <rect x="9.5" y="1" width="2.6" height="14" rx="1.3" fill="currentColor" />
          <rect x="13.5" y="4" width="2.6" height="9" rx="1.3" fill="var(--lh-accent)" opacity="0.88" />
          <rect x="17.5" y="6.5" width="2.6" height="5" rx="1.3" fill="currentColor" opacity="0.72" />
        </g>
      `
    case 'ops':
      return html`
        <g className="lh-motif" transform=${`translate(${cx - 10}, ${cy - 8})`}>
          <path d="M 1 9 L 5.5 9 L 8 3 L 11.5 13 L 14.5 7 L 19 7" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" />
          <circle cx="19" cy="7" r="2.2" fill="var(--lh-accent)" />
        </g>
      `
    case 'research':
      return html`
        <g className="lh-motif" transform=${`translate(${cx - 10}, ${cy - 8})`}>
          <polygon points="10,1.5 17.5,8 10,14.5 2.5,8" fill="none" stroke="currentColor" strokeWidth="1.9" strokeLinejoin="round" />
          <circle cx="10" cy="8" r="2.6" fill="var(--lh-accent)" />
        </g>
      `
  }
}

export function LaneHeadTile(props: LaneHeadTileProps) {
  const [failedSrc, setFailedSrc] = useState<string | null>(null)
  const coverSrc = resolveLaneCoverSrc(props.cover)
  const showCover = coverSrc !== null && failedSrc !== coverSrc
  const variant = hashLaneSeed(props.seed) % 4
  const isWide = props.size === 'flagship' || props.size === 'pb-flagship' || props.size === 'thumb'
  const archMeta = LANE_ARCHETYPE_META[props.archetype]
  const topicLabel = LANE_TOPIC_LABELS[props.topic]
  const showDot = Boolean(props.live) || props.tone === 'bad' || props.tone === 'warn'
  const dotTone = props.tone === 'bad' ? 'bad' : props.tone === 'warn' ? 'warn' : 'live'

  return html`
    <span
      className=${`lh-tile lh-tile--${props.size}${props.className ? ` ${props.className}` : ''}`}
      data-archetype=${props.archetype}
      data-topic=${props.topic}
      data-variant=${String(variant)}
      data-has-cover=${showCover ? 'true' : 'false'}
      data-live=${props.live ? 'true' : 'false'}
      aria-hidden=${props.alt === '' ? 'true' : undefined}
    >
      ${showCover
        ? html`
            <img
              className="lh-cover-img"
              src=${coverSrc}
              alt=${props.alt ?? `${archMeta.label} · ${topicLabel} 커버`}
              loading="lazy"
              decoding="async"
              onError=${() => setFailedSrc(coverSrc)}
            />
          `
        : html`
            <svg
              className="lh-crest-svg"
              viewBox=${isWide ? '0 0 84 60' : '0 0 48 48'}
              width="100%"
              height="100%"
              aria-hidden="true"
            >
              ${renderArchetypeFrame(props.archetype, isWide)}
              ${renderTopicMotif(props.topic, isWide ? (props.archetype === 'goal' ? 44 : 42) : 24, isWide ? (props.archetype === 'watch' ? 32 : 30) : (props.archetype === 'watch' ? 26 : 24))}
            </svg>
          `}
      ${showDot && html`
        <span className="lh-status-dot" data-tone=${dotTone} aria-hidden="true"></span>
      `}
    </span>
  `
}

/* ── Shared "종류 · 대표 헤드 설정" Floating Popover ────────────────── */

export interface LaneHeadPopoverProps {
  readonly testId: string
  readonly autoArchetype: LaneArchetype
  readonly currentArchetype: LaneArchetype
  readonly explicitArchetype: LaneArchetype | null
  readonly currentCover: string | null
  readonly topic: LaneTopicDomain
  readonly seed: string
  readonly hasOverride: boolean
  readonly disabled?: boolean
  readonly inheritedNote?: string | null
  readonly onSelectArchetype: (next: LaneArchetype | null) => void
  readonly onSelectCover: (next: string | null) => void
  readonly onResetAuto: () => void
  readonly onClose: () => void
}

export function LaneHeadPopover(props: LaneHeadPopoverProps) {
  const disabled = Boolean(props.disabled)
  const autoLabel = LANE_ARCHETYPE_META[props.autoArchetype].label

  return html`
    <div
      className="lh-popover"
      data-testid=${props.testId}
      role="dialog"
      aria-label="종류 · 대표 헤드 설정"
      onClick=${(e: ReactMouseEvent<HTMLDivElement>) => e.stopPropagation()}
    >
      <div className="lh-pop-head">
        <span className="lh-pop-title">종류 · 대표 헤드 설정</span>
        <button
          type="button"
          className="lh-pop-close"
          aria-label="대표 헤드 설정 닫기"
          onClick=${props.onClose}
        >
          ×
        </button>
      </div>

      ${props.inheritedNote && html`
        <p className="lh-pop-note">${props.inheritedNote}</p>
      `}

      <div className="lh-pop-section">
        <span className="lh-pop-label">레인 종류</span>
        <div className="lh-arch-grid">
          <button
            type="button"
            className="lh-arch-btn lh-arch-btn--auto"
            data-testid=${`${props.testId}-arch-auto`}
            aria-pressed=${props.explicitArchetype === null}
            disabled=${disabled}
            onClick=${() => props.onSelectArchetype(null)}
          >
            자동 분류 (${autoLabel})
          </button>
          ${LANE_ARCHETYPES.map((meta) => html`
            <button
              key=${meta.id}
              type="button"
              className="lh-arch-btn"
              data-testid=${`${props.testId}-arch-${meta.id}`}
              aria-pressed=${props.explicitArchetype === meta.id}
              disabled=${disabled}
              title=${meta.description}
              onClick=${() => props.onSelectArchetype(meta.id)}
            >
              ${meta.label}
            </button>
          `)}
        </div>
      </div>

      <div className="lh-pop-section">
        <div className="lh-pop-label-row">
          <span className="lh-pop-label">대표 헤드</span>
          ${props.currentCover !== null && !disabled && html`
            <button
              type="button"
              className="lh-link-btn"
              data-testid=${`${props.testId}-cover-clear`}
              onClick=${() => props.onSelectCover(null)}
            >
              커버 해제
            </button>
          `}
        </div>
        <div className="lh-cover-grid">
          <button
            type="button"
            className="lh-cover-opt"
            data-testid=${`${props.testId}-cover-svg`}
            aria-pressed=${props.currentCover === null}
            disabled=${disabled}
            onClick=${() => props.onSelectCover(null)}
          >
            <${LaneHeadTile}
              archetype=${props.currentArchetype}
              topic=${props.topic}
              seed=${props.seed}
              cover=${null}
              size="thumb"
              alt=""
            />
            <span className="lh-cover-name">기하학 시그니처</span>
          </button>
          ${BUILT_IN_LANE_COVERS.map((opt) => html`
            <button
              key=${opt.slug}
              type="button"
              className="lh-cover-opt"
              data-testid=${`${props.testId}-cover-${opt.slug}`}
              aria-pressed=${props.currentCover === opt.slug}
              disabled=${disabled}
              title=${opt.subtitle}
              onClick=${() => props.onSelectCover(opt.slug)}
            >
              <${LaneHeadTile}
                archetype=${props.currentArchetype}
                topic=${props.topic}
                seed=${props.seed}
                cover=${opt.slug}
                size="thumb"
                alt=""
              />
              <span className="lh-cover-name">${opt.label}</span>
            </button>
          `)}
        </div>
      </div>

      <div className="lh-pop-foot">
        <button
          type="button"
          className="lh-reset-btn"
          data-testid=${`${props.testId}-reset`}
          disabled=${disabled || !props.hasOverride}
          onClick=${props.onResetAuto}
        >
          자동 분류로 복원
        </button>
      </div>
    </div>
  `
}
