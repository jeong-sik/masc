import { useEffect, useEffectEvent, useState, type ComponentProps } from 'react'
import { currentSessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { currentAdmin } from './addon-operator'
import { AddonRowActions } from './addon-row-actions'
import type { StudyInstallation } from './study-control'
import { readStudyMaterial } from './study-results'

type Props = ComponentProps<typeof AddonRowActions> & { readonly study: StudyInstallation | null }
type Load =
  | { readonly kind: 'failed'; readonly revision: string; readonly message: string }
  | { readonly kind: 'ready'; readonly revision: string; readonly rows: Props['rows'] }

/** The installation normally has every row. With a paged quiz, request
 *  the evidence for its declared actions only on demand. An open form
 *  keeps its note when the revision changes but loses its old offer. */
export function InstallationRowActions({ study, ...props }: Props) {
  const [load, setLoad] = useState<Load | null>(null)
  const [attempt, setAttempt] = useState(0)
  const pages = study?.kind === 'study' ? study.pages : null
  const revision = pages?.revision
  const active = load?.revision === revision ? load : null
  const fetchRows = useEffectEvent(async (signal: AbortSignal) => {
    if (!pages || study?.kind !== 'study') return
    const epoch = currentSessionEpoch()
    const address = study.target.address
    const result = await readStudyMaterial(address, pages, study.results, null, epoch, signal)
    if (signal.aborted || !currentAdmin(epoch)) return
    if (!result.ok) {
      setLoad({ kind: 'failed', revision: pages.revision, message: result.error.message })
      return
    }
    const lane = `${address.instance_id}/${address.questions_lane}`
    setLoad({ kind: 'ready', revision: pages.revision, rows: result.value.rows.filter(row => row.lane_id === lane) })
  })

  // Once requested, follow a new revision even when the note editor covers
  // the load button. Repeated observations of the same version cost no reads.
  useEffect(() => {
    if (attempt === 0 || !revision) return
    const controller = new AbortController()
    void fetchRows(controller.signal)
    return () => controller.abort()
  }, [attempt, revision])

  const loading = attempt > 0 && active === null
  const start = () => {
    setLoad(null)
    setAttempt(count => count + 1)
  }
  const needed = !!pages && active?.kind !== 'ready'
  return html`
    ${needed && html`
      <div className="la-toolbar">
        <button type="button" className="btn-ghost" disabled=${loading || props.unavailable !== null}
          onClick=${start}>${loading ? '풀이 읽는 중…' : '문항별 작업 불러오기'}</button>
        ${active?.kind === 'failed' && html`<p role="alert">${active.message}</p>`}
      </div>
    `}
    <${AddonRowActions} schema=${props.schema} instance=${props.instance} send=${props.send}
      rows=${active?.kind === 'ready' ? active.rows : props.rows}
      unavailable=${props.unavailable ?? (needed ? '최신 풀이를 불러와 주세요.' : null)} />
  `
}
