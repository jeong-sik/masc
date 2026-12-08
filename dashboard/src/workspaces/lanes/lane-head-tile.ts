/**
 * Hybrid Representative Head tile (`LaneHeadTile`) & shared `종류 · 대표 헤드 설정`
 * popover (`LaneHeadPopover`) used across both `Lanes -> 목록` and `Lanes -> 패치베이`.
 *
 * - All 12 built-in `.webp` covers are Vite static imports (`img-src 'self' data:;`
 *   compliant, zero runtime `fetch()` requests).
 * - Procedural `poster-<hex>` slugs, auto de-duplicated siblings, and image `onError`
 *   fallbacks render the tactile 3-face isometric Bauhaus/Braun poster synthesizer.
 * - Zero JSX (React 19 + `htm` tagged templates), zero nested `<button>` elements.
 */

import { html } from '../../lib/html'
import { useEffect, useState, type MouseEvent as ReactMouseEvent } from 'react'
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
  defaultCoverThemeForArchetype,
  hashLaneSeed,
  isBuiltInCoverSlug,
  isPosterCoverSlug,
  LANE_ARCHETYPE_META,
  LANE_ARCHETYPES,
  LANE_TOPIC_LABELS,
  nextPosterCoverSlug,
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
  { slug: 'it-studio', label: '개발·배포', subtitle: '코드·리뷰·릴리스', src: coverItStudio },
  { slug: 'publishing-house', label: '출판·교열', subtitle: '원고·교정·조판', src: coverPublishingHouse },
  { slug: 'music-studio', label: '음악 제작', subtitle: '스템·믹싱·마스터', src: coverMusicStudio },
  { slug: 'goal-campaign', label: '목표 캠페인', subtitle: '목표·마일스톤', src: coverGoalCampaign },
  { slug: 'security-vault', label: '보안·감사', subtitle: '인증·권한·시크릿', src: coverSecurityVault },
  { slug: 'radar-telemetry', label: '인프라·관측', subtitle: '순찰·헬스·로그', src: coverRadarTelemetry },
  { slug: 'data-prism', label: '데이터·분석', subtitle: '통계·지표·벤치', src: coverDataPrism },
  { slug: 'design-atelier', label: '디자인·UI', subtitle: '화면·레이아웃·테마', src: coverDesignAtelier },
  { slug: 'incident-rescue', label: '장애 대응', subtitle: '긴급·핫픽스·복구', src: coverIncidentRescue },
  { slug: 'knowledge-archive', label: '지식·메모리', subtitle: '위키·색인·회고', src: coverKnowledgeArchive },
  { slug: 'schedule-chronos', label: '스케줄·배치', subtitle: '정기·예약·크론', src: coverScheduleChronos },
  { slug: 'solo-workbench', label: '단독 공방', subtitle: '단독 집중 작업', src: coverSoloWorkbench },
] as const

const COVER_SRC_BY_SLUG: Readonly<Record<BuiltInCoverSlug, string>> = {
  'it-studio': coverItStudio,
  'publishing-house': coverPublishingHouse,
  'music-studio': coverMusicStudio,
  'goal-campaign': coverGoalCampaign,
  'security-vault': coverSecurityVault,
  'radar-telemetry': coverRadarTelemetry,
  'data-prism': coverDataPrism,
  'design-atelier': coverDesignAtelier,
  'incident-rescue': coverIncidentRescue,
  'knowledge-archive': coverKnowledgeArchive,
  'schedule-chronos': coverScheduleChronos,
  'solo-workbench': coverSoloWorkbench,
}

export function resolveLaneCoverSrc(cover: string | null | undefined): string | null {
  const normalized = normalizeLaneCover(cover)
  if (normalized === null) return null
  if (isPosterCoverSlug(normalized)) return null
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
  | 'gallery'

export interface LaneHeadTileProps {
  readonly archetype: LaneArchetype
  readonly topic: LaneTopicDomain
  readonly seed: string
  readonly theme?: BuiltInCoverSlug
  readonly cover?: string | null
  readonly size: LaneHeadSize
  readonly live?: boolean
  readonly tone?: 'info' | 'bad' | 'warn' | 'idle'
  readonly alt?: string
  readonly className?: string
  readonly autoMode?: 'pinned' | 'curated' | 'poster'
}

export const AI_COVER_EXHAUSTED_NOTE = 'AI 크레딧/런타임 미사용 — 자동 포스터로 유지됩니다'
export const AI_COVER_UNAVAILABLE_STATUS = 'AI 미연결 · 자동 포스터 사용 중'
export const MAX_AUTO_AI_COVERS_PER_SESSION = 2

let sessionAiQuotaExhausted = false
let sessionAutoAiDrawsUsed = 0
let sessionAutoAiInFlight = false
const sessionAttemptedAutoAiAnchors = new Set<string>()

export function isAiCoverQuotaExhausted(): boolean {
  return sessionAiQuotaExhausted
}

export function tripAiCoverQuotaCircuitBreaker(): void {
  sessionAiQuotaExhausted = true
}

export function canStartAutoAiCoverDraw(scopedAnchorKey: string): boolean {
  return (
    !sessionAiQuotaExhausted
    && !sessionAutoAiInFlight
    && sessionAutoAiDrawsUsed < MAX_AUTO_AI_COVERS_PER_SESSION
    && !sessionAttemptedAutoAiAnchors.has(scopedAnchorKey)
  )
}

export function markAutoAiCoverDrawStarted(scopedAnchorKey: string): void {
  sessionAutoAiInFlight = true
  sessionAutoAiDrawsUsed += 1
  sessionAttemptedAutoAiAnchors.add(scopedAnchorKey)
}

export function markAutoAiCoverDrawFinished(): void {
  sessionAutoAiInFlight = false
}

export function resetAiCoverSessionForTest(): void {
  sessionAiQuotaExhausted = false
  sessionAutoAiDrawsUsed = 0
  sessionAutoAiInFlight = false
  sessionAttemptedAutoAiAnchors.clear()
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
  const archMeta = LANE_ARCHETYPE_META[props.archetype]
  const topicLabel = LANE_TOPIC_LABELS[props.topic]
  const resolvedTheme: BuiltInCoverSlug =
    props.theme
    ?? (typeof props.cover === 'string' && isBuiltInCoverSlug(props.cover)
      ? props.cover
      : defaultCoverThemeForArchetype(props.archetype))
  const posterSeed = isPosterCoverSlug(props.cover) ? `${props.cover}::${props.seed}` : props.seed
  const showDot = Boolean(props.live) || props.tone === 'bad' || props.tone === 'warn'
  const dotTone = props.tone === 'bad' ? 'bad' : props.tone === 'warn' ? 'warn' : 'live'

  return html`
    <span
      className=${`lh-tile lh-tile--${props.size}${props.className ? ` ${props.className}` : ''}`}
      data-archetype=${props.archetype}
      data-topic=${props.topic}
      data-theme-slug=${resolvedTheme}
      data-auto-mode=${props.autoMode ?? (showCover ? 'curated' : 'poster')}
      data-variant=${String(variant)}
      data-has-cover=${showCover ? 'true' : 'false'}
      data-live=${props.live ? 'true' : 'false'}
      aria-hidden=${props.alt === '' ? 'true' : undefined}
    >
      ${showCover
        ? html`
            <img
              className="lh-cover-img"
              src=${effectiveImgSrc}
              alt=${props.alt ?? `${archMeta.label} · ${topicLabel} 커버`}
              loading="lazy"
              decoding="async"
              onError=${() => setFailedSrc(coverSrc)}
            />
          `
        : html`
            <${LaneGenerativePoster}
              theme=${resolvedTheme}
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
  readonly autoArchetype: LaneArchetype
  readonly currentArchetype: LaneArchetype
  readonly explicitArchetype: LaneArchetype | null
  readonly currentCover: string | null
  readonly autoTheme?: BuiltInCoverSlug
  readonly topic: LaneTopicDomain
  readonly seed: string
  readonly hasOverride: boolean
  readonly disabled?: boolean
  readonly inheritedNote?: string | null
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
  const autoLabel = LANE_ARCHETYPE_META[props.autoArchetype].label
  const activeTheme = props.autoTheme ?? defaultCoverThemeForArchetype(props.currentArchetype)
  const isPosterPinned = isPosterCoverSlug(props.currentCover)
  const previewPosterSeed = isPosterPinned ? `${props.currentCover}::${props.seed}` : props.seed
  const showAiGenerateBtn =
    Boolean(props.isAdmin)
    && Boolean(props.aiCoverAvailable)
    && !props.aiQuotaExhausted
    && props.onGenerateAiCover !== undefined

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
          <span className="lh-pop-label">대표 헤드 (12종 · 자동 다양화)</span>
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
            title="키워드에 맞는 테마 커버를 자동 매칭하고, 같은 테마 형제 레인은 고유 포스터로 구분합니다"
            onClick=${() => props.onSelectCover(null)}
          >
            <${LaneHeadTile}
              archetype=${props.currentArchetype}
              topic=${props.topic}
              theme=${activeTheme}
              seed=${props.seed}
              cover=${activeTheme}
              size="pb-slim"
              alt=""
            />
            <span className="lh-mode-copy">
              <span className="lh-mode-title">자동 생성</span>
              <span className="lh-mode-sub">테마 매칭 · 중복 방지</span>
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
              topic=${props.topic}
              theme=${activeTheme}
              seed=${previewPosterSeed}
              cover=${null}
              size="pb-slim"
              alt=""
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
                topic=${props.topic}
                theme=${opt.slug}
                seed=${props.seed}
                cover=${opt.slug}
                size="gallery"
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
