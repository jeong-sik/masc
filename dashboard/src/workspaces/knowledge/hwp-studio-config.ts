/**
 * Same-origin Studio URL resolution for lazy `@rhwp/editor` HWP/HWPX editing.
 *
 * Kept intentionally free of `@rhwp/editor` imports so eager Dashboard chunks
 * never pull `@rhwp/editor` into the initial bundle. Private workspace
 * attachment bytes MUST NEVER be sent to a cross-origin Studio iframe (such as
 * `@rhwp/editor`'s default external `https://edwardkim.github.io/rhwp/`).
 */

export const MASC_HWP_STUDIO_META_NAME = 'masc-rhwp-studio-url'
export const MASC_HWP_STUDIO_ASSET_PATH = '/dashboard/assets/rhwp-studio/index.html'

export type HwpStudioUrlResolution =
  | { readonly kind: 'same_origin'; readonly studioUrl: string }
  | { readonly kind: 'unconfigured'; readonly expectedAssetPath: string; readonly metaName: string }
  | {
      readonly kind: 'cross_origin_rejected'
      readonly candidate: string
      readonly candidateOrigin: string
      readonly currentOrigin: string
    }
  | { readonly kind: 'invalid_url'; readonly candidate: string }

function readMetaStudioUrl(doc: Document | null): string {
  if (!doc || typeof doc.querySelector !== 'function') return ''
  const meta = doc.querySelector(`meta[name="${MASC_HWP_STUDIO_META_NAME}"]`)
  const raw = meta?.getAttribute('content')
  return typeof raw === 'string' ? raw.trim() : ''
}

export function resolveSameOriginHwpStudioUrl(
  explicitStudioUrl?: string,
  doc: Document | null = typeof document !== 'undefined' ? document : null,
  currentOrigin?: string,
): HwpStudioUrlResolution {
  const candidate =
    typeof explicitStudioUrl === 'string' && explicitStudioUrl.trim() !== ''
      ? explicitStudioUrl.trim()
      : readMetaStudioUrl(doc)

  if (!candidate) {
    return {
      kind: 'unconfigured',
      expectedAssetPath: MASC_HWP_STUDIO_ASSET_PATH,
      metaName: MASC_HWP_STUDIO_META_NAME,
    }
  }

  const origin = (
    currentOrigin !== undefined
      ? currentOrigin
      : typeof window !== 'undefined' && window.location
        ? window.location.origin
        : ''
  ).trim()

  if (!origin || origin === 'null') {
    return { kind: 'invalid_url', candidate }
  }

  let parsed: URL
  try {
    parsed = new URL(candidate, origin)
  } catch {
    return { kind: 'invalid_url', candidate }
  }

  if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') {
    return { kind: 'invalid_url', candidate }
  }

  if (parsed.origin !== origin) {
    return {
      kind: 'cross_origin_rejected',
      candidate,
      candidateOrigin: parsed.origin,
      currentOrigin: origin,
    }
  }

  return { kind: 'same_origin', studioUrl: parsed.href }
}

export function describeHwpStudioUrlRejection(
  resolution: Exclude<HwpStudioUrlResolution, { readonly kind: 'same_origin' }>,
): { readonly title: string; readonly detail: string } {
  switch (resolution.kind) {
    case 'unconfigured':
      return {
        title: '같은 origin의 HWP Studio 자산이 설정되지 않았습니다',
        detail: `비공개 첨부 보호를 위해 외부 Studio 프레임 연결을 차단했습니다. MASC 서버에 같은 origin의 Studio 자산(${resolution.expectedAssetPath})을 배치하고 <meta name="${resolution.metaName}" content="${resolution.expectedAssetPath}"> 또는 hwpStudioUrl로 연결한 뒤 다시 열어 주세요.`,
      }
    case 'cross_origin_rejected':
      return {
        title: '외부 origin의 HWP Studio 프레임은 보안상 차단됩니다',
        detail: `비공개 첨부 바이트가 외부(${resolution.candidateOrigin})로 전송되지 않도록 편집을 차단했습니다. 현재 origin(${resolution.currentOrigin})의 Studio 자산(${MASC_HWP_STUDIO_ASSET_PATH})으로 설정해 주세요.`,
      }
    case 'invalid_url':
      return {
        title: 'HWP Studio URL 형식이 올바르지 않습니다',
        detail: `설정된 Studio 경로(${resolution.candidate})를 해석할 수 없습니다. 같은 origin의 http(s) 경로(${MASC_HWP_STUDIO_ASSET_PATH})를 지정해 주세요.`,
      }
  }
}
