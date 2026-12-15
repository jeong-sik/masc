import { useLayoutEffect, useRef, useState, type ChangeEvent } from 'react'
import { googleWebClient, type GoogleWebClient } from '../../lib/google-workspace'
import { html } from '../../lib/html'
import './oauth-client.css'

/** Local preview only. The existing explicit save sends the two fields. */
export function GoogleOAuthImport({ callbackUrl, busy, onImport }: {
  readonly callbackUrl: string
  readonly busy: boolean
  readonly onImport: (client: GoogleWebClient) => void
}) {
  const [problem, setProblem] = useState<string | null>(null)
  const pending = useRef<File | null>(null)
  useLayoutEffect(() => () => { pending.current = null }, [callbackUrl, busy])

  async function read(event: ChangeEvent<HTMLInputElement>) {
    const input = event.currentTarget
    const file = input.files?.[0]
    input.value = ''
    if (!file || busy) return
    pending.current = file
    setProblem(null)
    // Replacing a file invalidates its fields, even if the new read fails.
    onImport({ clientId: '', clientSecret: '' })
    // A manual edit while the file is loading takes precedence.
    const form = input.form
    const cancel = () => { if (pending.current === file) pending.current = null }
    form?.addEventListener('input', cancel)
    try {
      const result = googleWebClient(await file.text(), callbackUrl)
      if (pending.current !== file || !input.isConnected) return
      if (result.ok) onImport(result.value)
      else setProblem(result.message)
    } catch {
      if (pending.current === file) setProblem('파일을 열 수 없습니다. 직접 입력하거나 다시 선택하세요.')
    } finally {
      form?.removeEventListener('input', cancel)
      cancel()
    }
  }

  return html`
    <div className="ap-google-import">
      <label>
        <strong>Google OAuth JSON 불러오기</strong>
        <input type="file" accept=".json,application/json" disabled=${busy} onChange=${read} />
      </label>
      <span>웹 앱 파일에서 ID와 Secret을 채웁니다. 파일은 브라우저에서만 읽고, 저장을 누르면 두 값을 전송합니다.</span>
      ${problem && html`<span role="alert" className="ap-error">${problem}</span>`}
    </div>
  `
}
