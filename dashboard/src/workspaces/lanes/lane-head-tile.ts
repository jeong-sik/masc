/**
 * Hybrid Representative Head tile (`LaneHeadTile`) & the `종류 · 대표 헤드 설정`
 * popover (`LaneHeadPopover`) of `Lanes -> 패치베이`.
 *
 * - All 12 built-in `.webp` covers are Vite static imports (`img-src 'self' data:;`
 *   compliant, zero runtime `fetch()` requests).
 * - A patch with no cover, a procedural `poster-<hex>` slug and an image that fails to
 *   load render the tactile 3-face isometric Bauhaus/Braun poster synthesizer.
 * - Zero JSX (React 19 + `htm` tagged templates), zero nested `<button>` elements.
 */

import { html } from '../../lib/html'
import { Fragment, useEffect, useState } from 'react'
import { appendAttachmentQuery, isWorkspaceAttachmentPath } from '../../lib/keeper-media'
import { acquireWorkspaceMediaDataUrl } from '../../lib/workspace-media-cache'
import coverDataPrism from '../../assets/lanes/cover-data-prism.webp'
import coverDesignAtelier from '../../assets/lanes/cover-design-atelier.webp'
import coverGoalCampaign from '../../assets/lanes/cover-goal-campaign.webp'
import coverIncidentRescue from '../../assets/lanes/cover-incident-rescue.webp'
import coverItStudio from '../../assets/lanes/cover-it-studio.webp'
import coverKnowledgeArchive from '../../assets/lanes/cover-knowledge-archive.webp'
import coverMusicStudio from '../../assets/lanes/cover-music-studio.webp'
import coverPublishingHouse from '../../assets/lanes/cover-publishing-house.webp'
import coverRadarTelemetry from '../../assets/lanes/cover-radar-telemetry.webp'
import coverScheduleChronos from '../../assets/lanes/cover-schedule-chronos.webp'
import coverSecurityVault from '../../assets/lanes/cover-security-vault.webp'
import coverSoloWorkbench from '../../assets/lanes/cover-solo-workbench.webp'
import { LaneGenerativePoster } from './lane-generative-poster'
import {
  BUILT_IN_COVER_SLUGS,
  defaultCoverThemeForArchetype,
  hashLaneSeed,
  isBuiltInCoverSlug,
  isPosterCoverSlug,
  LANE_ARCHETYPES,
  nextPosterCoverSlug,
  normalizeLaneCover,
  type BuiltInCoverSlug,
  type LaneArchetype,
} from './lane-identity'
import './lane-head.css'

interface BuiltInCover {
  readonly label: string
  readonly subtitle: string
  readonly src: string
}

/** Each shipped cover's picture and words. A slug with no entry here does not compile. */
const BUILT_IN_COVERS: Readonly<Record<BuiltInCoverSlug, BuiltInCover>> = {
  'it-studio': { label: '개발·배포', subtitle: '코드·리뷰·릴리스', src: coverItStudio },
  'publishing-house': { label: '출판·교열', subtitle: '원고·교정·조판', src: coverPublishingHouse },
  'music-studio': { label: '음악 제작', subtitle: '스템·믹싱·마스터', src: coverMusicStudio },
  'goal-campaign': { label: '마일스톤', subtitle: '목표 단계·달성', src: coverGoalCampaign },
  'security-vault': { label: '보안·감사', subtitle: '인증·권한·시크릿', src: coverSecurityVault },
  'radar-telemetry': { label: '인프라·관측', subtitle: '순찰·헬스·로그', src: coverRadarTelemetry },
  'data-prism': { label: '데이터·분석', subtitle: '통계·지표·벤치', src: coverDataPrism },
  'design-atelier': { label: '디자인·UI', subtitle: '화면·레이아웃·테마', src: coverDesignAtelier },
  'incident-rescue': { label: '장애 대응', subtitle: '긴급·핫픽스·복구', src: coverIncidentRescue },
  'knowledge-archive': { label: '지식·메모리', subtitle: '위키·색인·회고', src: coverKnowledgeArchive },
  'schedule-chronos': { label: '스케줄·배치', subtitle: '정기·예약·크론', src: coverScheduleChronos },
  'solo-workbench': { label: '단독 공방', subtitle: '단독 집중 작업', src: coverSoloWorkbench },
}

export interface BuiltInCoverOption extends BuiltInCover {
  readonly slug: BuiltInCoverSlug
}

export const BUILT_IN_LANE_COVERS: readonly BuiltInCoverOption[] =
  BUILT_IN_COVER_SLUGS.map((slug) => ({ slug, ...BUILT_IN_COVERS[slug] }))

export function resolveLaneCoverSrc(cover: string | null | undefined): string | null {
  const normalized = normalizeLaneCover(cover)
  if (normalized === null) return null
  if (isPosterCoverSlug(normalized)) return null
  if (isBuiltInCoverSlug(normalized)) return BUILT_IN_COVERS[normalized].src
  if (normalized.startsWith('/')) return normalized
  return null
}

export type LaneHeadSize =
  | 'flagship'
  | 'pb-flagship'
  | 'pb-slim'
  | 'thumb'
  | 'gallery'

export interface LaneHeadTileProps {
  /** The kind a person chose; null draws the neutral accent and names no kind. */
  readonly archetype: LaneArchetype | null
  /** What the poster varies by: the same seed always draws the same poster. */
  readonly seed: string
  /** The cover a person chose; null draws the seed's own poster. */
  readonly cover: string | null
  readonly size: LaneHeadSize
  readonly live?: boolean
  readonly tone?: 'info' | 'bad' | 'warn' | 'idle'
  readonly className?: string
}

export const AI_COVER_EXHAUSTED_NOTE = 'AI 크레딧이나 런타임을 쓸 수 없어 커버를 바꾸지 않았습니다'
export const AI_COVER_UNAVAILABLE_STATUS = 'AI 이미지 런타임이 없어 AI 커버를 만들 수 없습니다'

let sessionAiQuotaExhausted = false

export function isAiCoverQuotaExhausted(): boolean {
  return sessionAiQuotaExhausted
}

export function tripAiCoverQuotaCircuitBreaker(): void {
  sessionAiQuotaExhausted = true
}

export function resetAiCoverSessionForTest(): void {
  sessionAiQuotaExhausted = false
}

export function LaneHeadTile(props: LaneHeadTileProps) {
  const [failedSrc, setFailedSrc] = useState<string | null>(null)
  const [attachmentData, setAttachmentData] = useState<{
    readonly src: string
    readonly dataUrl: string
  } | null>(null)
  const coverSrc = resolveLaneCoverSrc(props.cover)
  const isAttachment = coverSrc !== null && isWorkspaceAttachmentPath(coverSrc)

  useEffect(() => {
    if (!isAttachment || coverSrc === null) return undefined
    const controller = new AbortController()
    const sizedPath = appendAttachmentQuery(coverSrc, { maxPx: 320 })
    void acquireWorkspaceMediaDataUrl(sizedPath, { signal: controller.signal }).then((res) => {
      if (controller.signal.aborted) return
      if (res.ok) {
        setAttachmentData({ src: coverSrc, dataUrl: res.value.dataUrl })
      } else {
        setFailedSrc(coverSrc)
      }
    })
    return () => controller.abort()
  }, [isAttachment, coverSrc])

  const effectiveImgSrc = isAttachment
    ? (attachmentData?.src === coverSrc ? attachmentData.dataUrl : null)
    : coverSrc
  const showCover = effectiveImgSrc !== null && failedSrc !== coverSrc
  const variant = hashLaneSeed(props.seed) % 4
  const isWide =
    props.size === 'flagship'
    || props.size === 'pb-flagship'
    || props.size === 'thumb'
    || props.size === 'gallery'
  const posterTheme: BuiltInCoverSlug = props.cover !== null && isBuiltInCoverSlug(props.cover)
    ? props.cover
    : defaultCoverThemeForArchetype(props.archetype)
  const posterSeed = isPosterCoverSlug(props.cover) ? `${props.cover}::${props.seed}` : props.seed
  const showDot = Boolean(props.live) || props.tone === 'bad' || props.tone === 'warn'
  const dotTone = props.tone === 'bad' ? 'bad' : props.tone === 'warn' ? 'warn' : 'live'

  return html`
    <span
      className=${`lh-tile lh-tile--${props.size}${props.className ? ` ${props.className}` : ''}`}
      data-archetype=${props.archetype ?? undefined}
      data-variant=${String(variant)}
      data-has-cover=${showCover ? 'true' : 'false'}
      data-live=${props.live ? 'true' : 'false'}
      aria-hidden="true"
    >
      ${showCover
        ? html`
            <img
              className="lh-cover-img"
              src=${effectiveImgSrc}
              alt=""
              loading="lazy"
              decoding="async"
              onError=${() => setFailedSrc(coverSrc)}
            />
          `
        : html`
            <${LaneGenerativePoster}
              theme=${posterTheme}
              seed=${posterSeed}
              wide=${isWide}
            />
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
  /** The kind chosen so far; null when none is. */
  readonly currentArchetype: LaneArchetype | null
  readonly currentCover: string | null
  readonly seed: string
  readonly hasOverride: boolean
  readonly disabled?: boolean
  readonly isAdmin?: boolean
  readonly aiCoverAvailable?: boolean
  readonly aiQuotaExhausted?: boolean
  readonly aiGenerating?: boolean
  readonly aiStatusNote?: string | null
  readonly onGenerateAiCover?: () => void
  readonly onSelectArchetype: (next: LaneArchetype | null) => void
  readonly onSelectCover: (next: string | null) => void
  readonly onResetAuto: () => void
  readonly onClose: () => void
}

export function LaneHeadPopover(props: LaneHeadPopoverProps) {
  const disabled = Boolean(props.disabled)
  const isPosterPinned = isPosterCoverSlug(props.currentCover)
  const showAiGenerateBtn =
    Boolean(props.isAdmin)
    && Boolean(props.aiCoverAvailable)
    && !props.aiQuotaExhausted
    && props.onGenerateAiCover !== undefined

  return html`
    <${Fragment}>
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

      <div className="lh-pop-section">
        <span className="lh-pop-label">종류</span>
        <p className="lh-pop-note" data-testid=${`${props.testId}-arch-note`}>
          종류는 표시·분류용이에요. 신호 흐름은 바뀌지 않아요.
        </p>
        <div className="lh-arch-grid">
          <button
            type="button"
            className="lh-arch-btn lh-arch-btn--none"
            data-testid=${`${props.testId}-arch-none`}
            aria-pressed=${props.currentArchetype === null}
            disabled=${disabled}
            onClick=${() => props.onSelectArchetype(null)}
          >
            고르지 않음
          </button>
          ${LANE_ARCHETYPES.map((meta) => html`
            <button
              key=${meta.id}
              type="button"
              className="lh-arch-btn"
              data-testid=${`${props.testId}-arch-${meta.id}`}
              aria-pressed=${props.currentArchetype === meta.id}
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

        <div className="lh-mode-row">
          <button
            type="button"
            className="lh-mode-btn"
            data-testid=${`${props.testId}-cover-svg`}
            aria-pressed=${props.currentCover === null}
            disabled=${disabled}
            title="커버를 고르지 않은 패치는 패치마다 다른 포스터를 씁니다"
            onClick=${() => props.onSelectCover(null)}
          >
            <${LaneHeadTile}
              archetype=${props.currentArchetype}
              seed=${props.seed}
              cover=${null}
              size="pb-slim"
            />
            <span className="lh-mode-copy">
              <span className="lh-mode-title">기본 포스터</span>
              <span className="lh-mode-sub">패치마다 다른 구도</span>
            </span>
          </button>

          <button
            type="button"
            className="lh-mode-btn"
            data-testid="lane-head-reroll"
            aria-pressed=${isPosterPinned}
            disabled=${disabled}
            title="클릭할 때마다 새 시드의 등각 바우하우스 포스터 구도를 생성합니다"
            onClick=${() => props.onSelectCover(nextPosterCoverSlug(props.currentCover, props.seed))}
          >
            <${LaneHeadTile}
              archetype=${props.currentArchetype}
              seed=${props.seed}
              cover=${isPosterPinned ? props.currentCover : null}
              size="pb-slim"
            />
            <span className="lh-mode-copy">
              <span className="lh-mode-title">새 포스터 구도</span>
              <span className="lh-mode-sub">
                ${isPosterPinned ? props.currentCover : '시드 변주 생성'}
              </span>
            </span>
          </button>
        </div>

        ${showAiGenerateBtn
          ? html`
              <button
                type="button"
                className="lh-ai-btn"
                data-testid="lane-head-ai-generate"
                disabled=${disabled || Boolean(props.aiGenerating)}
                onClick=${() => props.onGenerateAiCover?.()}
              >
                <span className="lh-ai-dot" aria-hidden="true"></span>
                <span>${props.aiGenerating ? '생성 중…' : 'AI 커버 생성'}</span>
              </button>
            `
          : props.aiStatusNote
            ? html`<p className="lh-ai-note" data-testid="lane-head-ai-note">${props.aiStatusNote}</p>`
            : html`<p className="lh-ai-status" data-testid="lane-head-ai-status">${AI_COVER_UNAVAILABLE_STATUS}</p>`}

        ${showAiGenerateBtn && props.aiStatusNote && html`
          <p className="lh-ai-note" data-testid="lane-head-ai-note">${props.aiStatusNote}</p>
        `}

        <div className="lh-cover-grid lh-cover-grid--12">
          ${BUILT_IN_LANE_COVERS.map((opt) => html`
            <button
              key=${opt.slug}
              type="button"
              className="lh-cover-opt"
              data-testid=${`${props.testId}-cover-${opt.slug}`}
              aria-pressed=${props.currentCover === opt.slug}
              disabled=${disabled}
              title=${`${opt.label} · ${opt.subtitle}`}
              onClick=${() => props.onSelectCover(opt.slug)}
            >
              <${LaneHeadTile}
                archetype=${props.currentArchetype}
                seed=${props.seed}
                cover=${opt.slug}
                size="gallery"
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
          기본값으로 되돌리기
        </button>
      </div>
    <//>
  `
}
