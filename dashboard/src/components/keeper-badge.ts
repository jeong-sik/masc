// Keeper attribution primitive — two-channel identity (OKLCH slot + collision-free sigil)
// with soft-tinted chip surface (16% bg / 35% border) and optional 28–36px portrait.png thumbnail.

import { html } from '../lib/html'
import { type ReactElement, useState } from 'react'
import { useAuthenticatedPortrait } from '../lib/portrait-cache'

// FNV-1a 32-bit hash mapped onto 1..12 (1-indexed OKLCH keeper slot).
function hash12(str: string): number {
  let h = 0x811c9dc5
  for (let i = 0; i < str.length; i++) {
    h ^= str.charCodeAt(i)
    h = Math.imul(h, 0x01000193)
  }
  return ((h >>> 0) % 12) + 1
}

export function kSlot(id: string): number {
  return hash12(String(id))
}

/**
 * Collision-resistant 2-letter monogram for a keeper ID.
 * Multi-segment hyphenated names take the first and last segment initials
 * (`code-reviewer-sister` -> `CS`, `e-masc-the-leader` -> `EL`, `foo-bar` -> `FB`)
 * so sibling keepers in the same family never collapse onto the same monogram.
 * Single-segment IDs take the first 2 alphanumeric characters.
 */
export function kSigil(id: string): string {
  const cleaned = String(id).normalize('NFC').replace(/[^\p{L}\p{N}-]/gu, '')
  const parts = cleaned.split('-').filter(Boolean)
  if (parts.length >= 2) {
    const first = Array.from(parts[0]!)
    const last = Array.from(parts[parts.length - 1]!)
    if (first[0] && last[0]) {
      return (first[0] + last[0]).toUpperCase()
    }
  }
  return Array.from(cleaned.replace(/-/g, '')).slice(0, 2).join('').toUpperCase() || '?'
}

export function keeperPortraitUrl(id: string, size = 64): string {
  return `/api/v1/keepers/${encodeURIComponent(id)}/portrait.png?size=${size}`
}

export type KeeperBadgeSize = 'sm' | 'md'

interface KeeperBadgeCommonProps {
  id: string
  name?: string
  title?: string
  beat?: boolean
  /** Render the portrait with a 1.5px slot ring (falls back to the sigil on error). */
  portrait?: boolean | string
}

/** A chip (design-system chip-* tokens): one size, its avatar fitted to the chip. */
interface KeeperBadgeChipProps extends KeeperBadgeCommonProps {
  variant?: 'full'
  size?: never
}

/** The avatar alone (`sigil`), or the avatar beside the name with no chip box (`persona`). */
interface KeeperBadgeAvatarProps extends KeeperBadgeCommonProps {
  variant: 'sigil' | 'persona'
  size?: KeeperBadgeSize
}

/** The name alone, in the keeper's colour. */
interface KeeperBadgeNameProps extends KeeperBadgeCommonProps {
  variant: 'name'
  size?: never
}

export type KeeperBadgeProps = KeeperBadgeChipProps | KeeperBadgeAvatarProps | KeeperBadgeNameProps
export type KeeperBadgeVariant = NonNullable<KeeperBadgeProps['variant']>

export function KeeperBadge(props: KeeperBadgeProps): ReactElement {
  const { id, name, title, beat = false, portrait = false } = props
  const variant: KeeperBadgeVariant = props.variant ?? 'full'
  // A chip sizes its avatar from the chip; the sm classes give the sigil its small type.
  const size: KeeperBadgeSize = props.variant === 'sigil' || props.variant === 'persona' ? props.size ?? 'md' : 'sm'
  // The chip and the persona print the name beside the avatar, so the avatar is decoration there.
  const avatarDecorative = variant === 'full' || variant === 'persona'
  const slot = kSlot(id)
  const display = name ?? id
  const sigil = kSigil(display)
  const [failedSrc, setFailedSrc] = useState<string | null>(null)

  const portraitSrc = typeof portrait === 'string'
    ? portrait
    : portrait === true
      ? keeperPortraitUrl(id, 64)
      : null

  const authenticatedPortraitSrc = useAuthenticatedPortrait(portraitSrc)
  const showPortrait = authenticatedPortraitSrc !== null && failedSrc !== authenticatedPortraitSrc

  const avatarEl = showPortrait
    ? html`
        <img
          className=${`kb-portrait kb-portrait--${size}${beat ? ' kb-beat' : ''}`}
          src=${authenticatedPortraitSrc}
          data-portrait-url=${portraitSrc ?? undefined}
          alt=${avatarDecorative ? '' : display}
          aria-hidden=${avatarDecorative ? 'true' : undefined}
          loading="lazy"
          decoding="async"
          onError=${() => setFailedSrc(authenticatedPortraitSrc)}
        />
      `
    : html`
        <span
          className=${`kb-sigil kb-sigil--${size}${beat ? ' kb-beat' : ''}`}
          aria-hidden=${avatarDecorative ? 'true' : 'false'}
        >${sigil}</span>
      `

  if (variant === 'sigil') {
    return html`
      <span
        className=${`kb-root kb-slot-${slot}`}
        data-keeper-slot=${slot}
        title=${title || display}
        aria-label=${display}
      >${avatarEl}</span>
    `
  }

  if (variant === 'name') {
    return html`
      <span className=${`kb-name kb-slot-${slot}`} data-keeper-slot=${slot} title=${title}>
        ${display}
      </span>
    `
  }

  if (variant === 'persona') {
    return html`
      <span className=${`kb-persona kb-slot-${slot}`} data-keeper-slot=${slot} title=${title}>
        ${avatarEl}
        <span className="kb-name">${display}</span>
      </span>
    `
  }

  return html`
    <span
      className=${`kb-chip kb-slot-${slot}`}
      data-keeper-slot=${slot}
      title=${title}
    >
      ${avatarEl}
      <span className="kb-label">${display}</span>
    </span>
  `
}
