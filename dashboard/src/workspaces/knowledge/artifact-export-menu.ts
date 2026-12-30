import { type ReactElement, useEffect, useRef, useState } from 'react'
import { isHtmlFormat, type ArtifactFormat } from '../../api/artifact-format'
import { DOCUMENT_RENDERER_MISSING_MESSAGE, DOCUMENT_RENDERER_SETUP_COMMAND } from '../../api/attachments'
import {
  ARTIFACT_EXPORT_FORMATS,
  type ArtifactExportFormat,
  exportPublishedArtifact,
} from '../../api/published-artifact-export'
import { PopoverMenu } from '../../components/primitives/popover-menu'
import type { ApiError } from '../../core/transport'
import { html } from '../../lib/html'
import { pushShellToast } from '../../shell/shell-state'

const FORMAT_COPY: Readonly<Record<ArtifactExportFormat, { readonly label: string; readonly description: string }>> = {
  pdf: { label: 'PDF', description: '화면에 보이는 모습' },
  hwpx: { label: 'HWPX', description: '한글 문서' },
  hwp: { label: 'HWP', description: '이전 형식의 한글 문서' },
  docx: { label: 'DOCX', description: 'Word 문서' },
  pptx: { label: 'PPTX', description: '소제목마다 슬라이드 한 장' },
  xlsx: { label: 'XLSX', description: '표마다 시트 한 장' },
  markdown: { label: 'Markdown', description: '그림까지 한 파일' },
  html: { label: 'HTML', description: '그림까지 한 파일' },
}

function failureMessage(error: ApiError, label: string): string {
  switch (error.code) {
    case 'no_table':
      return `표가 없어 ${label}로 내보낼 수 없습니다.`
    case 'image_missing':
      return `${DOCUMENT_RENDERER_MISSING_MESSAGE} (${DOCUMENT_RENDERER_SETUP_COMMAND})`
    case 'artifact_export_in_progress':
      return '앞서 요청한 파일을 만드는 중입니다. 그 파일이 저장된 뒤 다시 시도하세요.'
    case 'payload_too_large':
      return '글과 그림을 합친 크기가 커서 내보낼 수 없습니다.'
    case 'document_refused':
      return `이 산출물을 ${label}로 바꾸지 못했습니다.`
    case 'renderer_unavailable':
      return '문서 변환기가 응답하지 않습니다. 잠시 뒤 다시 시도하세요.'
    default:
      return error.message
  }
}

/** What 「다운로드」 saves already. An exported HTML file would also run the scripts of a page that carries them. */
function downloadedAs(format: ArtifactFormat): ArtifactExportFormat {
  return isHtmlFormat(format) ? 'html' : 'markdown'
}

/** Converts the shown revision to the formats that 「다운로드」 does not give. */
export function ArtifactExportMenu(props: {
  readonly artifactId: string
  readonly revision: number
  readonly format: ArtifactFormat
}): ReactElement {
  const [exporting, setExporting] = useState<ArtifactExportFormat | null>(null)
  const mounted = useRef(true)
  useEffect(() => {
    mounted.current = true
    return () => { mounted.current = false }
  }, [])

  const run = async (format: ArtifactExportFormat) => {
    const { label } = FORMAT_COPY[format]
    setExporting(format)
    // The file still arrives when the reader has moved on to another artifact.
    const saved = await exportPublishedArtifact({ id: props.artifactId, revision: props.revision }, format)
    if (saved.ok) pushShellToast(`${label} 파일을 저장했습니다.`, 'success')
    else pushShellToast(failureMessage(saved.error, label), saved.error.status === 422 ? 'warning' : 'error')
    if (mounted.current) setExporting(null)
  }

  return html`
    <${PopoverMenu}
      align="right"
      triggerLabel=${exporting === null ? '내보내기' : `${FORMAT_COPY[exporting].label} 만드는 중…`}
      triggerClassName="btn-ghost"
      triggerTestId="artifact-export-trigger"
      triggerWaits=${exporting !== null}
      popoverTestId="artifact-export-menu"
      ariaLabel="다른 형식으로 내보내기"
      items=${ARTIFACT_EXPORT_FORMATS.filter((format) => format !== downloadedAs(props.format)).map((format) => ({
        id: `export-${format}`,
        testId: `artifact-export-${format}`,
        ...FORMAT_COPY[format],
        onSelect: () => void run(format),
      }))}
    />
  `
}
