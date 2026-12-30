/** How a published revision is written, as the server names it. */
export const ARTIFACT_FORMATS = ['markdown', 'html', 'html_with_scripts'] as const
export type ArtifactFormat = (typeof ARTIFACT_FORMATS)[number]

export function isArtifactFormat(raw: unknown): raw is ArtifactFormat {
  return ARTIFACT_FORMATS.some((format) => format === raw)
}

/** Whether the body is a page. A page with scripts shows, hydrates and exports as any other until it is started. */
export function isHtmlFormat(format: ArtifactFormat): boolean {
  switch (format) {
    case 'markdown':
      return false
    case 'html':
    case 'html_with_scripts':
      return true
  }
}

export function artifactFormatLabel(format: ArtifactFormat): string {
  switch (format) {
    case 'markdown':
      return 'MARKDOWN'
    case 'html':
      return 'HTML'
    case 'html_with_scripts':
      return 'HTML · 스크립트'
  }
}
