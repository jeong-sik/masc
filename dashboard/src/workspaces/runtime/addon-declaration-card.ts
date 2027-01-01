/**
 * Lanes → Add-ons: the declaration file of the picked module. An admin
 * reads it, edits it, saves it, removes it, and switches the module on or off;
 * the server guards both routes with CanAdmin and validates every text it is sent.
 *
 * Two things are true at once, and the card goes by both: the file as it is,
 * which the card reads, and what the server last applied, which the list
 * says. The server applies a saved file on a later pass, so for a while the
 * file is ahead of the list.
 *
 * A save names the revision the text was read at. When the file changed in
 * between, the server refuses the save and the draft stays as typed: reading
 * the file again is the reader's own step, because it replaces the draft.
 */

import { html } from '../../lib/html'
import { useEffect, useId, useLayoutEffect, useRef, useState, type ReactNode, type SyntheticEvent } from 'react'
import { Webhook } from 'lucide-react'
import { currentSessionEpoch, isEpochCurrent } from '../../core'
import { pushShellToast } from '../../shell/shell-state'
import { enabledToGoBy, type DeclarationDocument } from './addon-declaration'
import { readDeclaration, writeDeclaration } from './addon-declaration-api'
import { AddonDeclarationRemoval } from './addon-declaration-removal'
import type { ImpactTarget } from './addon-impact'
import {
  fileEntryOf,
  fileRecordEntryOf,
  inputRowsOf,
  isLaneOutputChange,
  isRecordChange,
  recordRowsOf,
  requestEditedText,
  type BindingStringChange,
  type InputCandidate,
  type InputChange,
} from './addon-inputs'
import { AddonInputsSection, AddonRecordsSection } from './addon-inputs-section'
import { installationVersions, StudyFileChoice } from './study-file-versions'
import { changedWebhookNotice, fetchLaneAddonWebhooks, matchesWebhookSource, type WebhookDeclarationInventory, type WebhookEditorChange } from './addon-webhooks'
import { AddonWebhooksPanel } from './addon-webhooks-panel'
import type { RackVisibility, RunMove } from './addon-rack'

const REVISION_SHOWN = 12
const MIN_ROWS = 8
const MAX_ROWS = 28

/** The run of the module, and what the rack knows of a move to another. */
export interface DeclarationRun {
  /** The run the module's worker record states; null when no record does. */
  readonly applied: string | null
  /** The runs the rack has, to choose from. Any other name starts a run of its own. */
  readonly known: readonly string[]
  /** What a move to the target changes. `declaredRun` is the run the file names, where this card has read one. */
  readonly moveOf: (targetRun: string, declaredRun: string | null) => RunMove
  /** Told the run the file names each time this card reads the file; null when it reads none. */
  readonly onRead: (declaredRun: string | null) => void
  /** Keepers that subscribe to this module. A subscription names the run, so theirs stay with the run it leaves. */
  readonly subscribers: readonly string[]
}

/** What the rack knows of the module's inputs, beside what the file says of them. */
export interface DeclarationInputs {
  /** The binding the module's worker record states; null when no record does. */
  readonly workerBinding: unknown
  /** The outputs a module of that run can be joined to. */
  readonly candidatesOf: (runId: string) => readonly InputCandidate[]
  /** Current worker read visibility, used to warn before saving a narrowing `lane_output` wire. */
  readonly visibility?: RackVisibility | null
}

export interface AddonDeclarationCardProps {
  readonly sourcePath: string
  /** The selected module can lose its path to another installation before a read. */
  readonly installationId?: string
  readonly impactTarget?: ImpactTarget | null
  readonly impactKey?: string | null
  /** True when the selected installation runs the carried `webhook` package. */
  readonly isWebhookPackage?: boolean
  readonly studyRecords?: boolean
  readonly studyFileVersions?: boolean
  readonly settingsLink?: boolean
  readonly guided?: boolean
  /** The declaration's `enabled` as the server last applied it. A saved file is applied on the server's next pass. */
  readonly enabled: boolean
  /** The revision of the file as the server last read it, from the list; null when the list carries none. */
  readonly listedRevision: string | null
  /** How many declaration saves were answered after their card was gone. The card that is there then reads the file again. */
  readonly lateSaves: number
  readonly run: DeclarationRun
  readonly inputs: DeclarationInputs
  /**
   * Called when a save or a removal is answered: the list is asked for again, though that read may still come
   * before the pass that applies it. `cardGone` says the card that made the request was no longer drawn.
   */
  readonly onSaved: (cardGone: boolean) => void
}

interface Notice {
  readonly tone: 'err' | 'ok'
  readonly text: string
}

const wrongInstallation: Notice = { tone: 'err', text: '선택한 설치의 파일인지 확인할 수 없습니다. 모듈 목록을 새로고침하세요.' }

function WiringOptions({ guided, children }: { readonly guided: boolean; readonly children: ReactNode }) {
  if (!guided) return children
  return html`
    <details className="lw-advanced">
      <summary>고급 연결 · 실행 그룹과 입력 변경</summary>
      <div className="lw-stack">
        <small>같은 그룹에 속한 Add-on은 허용된 결과를 주고받을 수 있습니다. 그룹을 옮기면 기존 연결이나 구독이 끊길 수 있습니다.</small>
        ${children}
      </div>
    </details>
  `
}

export function AddonDeclarationCard(props: AddonDeclarationCardProps) {
  /** The file the draft was started from; its revision is what a save names. */
  const [read, setRead] = useState<DeclarationDocument | null>(null)
  /**
   * The file as this card last saw it, and the count of late saves at that time; null before the first read and
   * after a read that failed. It is read when the card is drawn, when the list moves and when a save made from
   * another card is answered, and it is the answer of a save made here.
   */
  const [seen, setSeen] = useState<{ readonly document: DeclarationDocument; readonly lateSaves: number } | null>(null)
  /** What this card holds of the file. The tab is told the run it names: the module's other cards go by it too. */
  const see = (document: DeclarationDocument | null) => {
    setSeen(document === null ? null : { document, lateSaves: props.lateSaves })
    props.run.onRead(document === null ? null : document.runId)
  }
  /** Whether this card is still drawn when a save it made is answered. */
  const drawn = useRef(true)
  const background = useRef<AbortController | null>(null)
  const editing = useRef(false)
  useLayoutEffect(() => {
    drawn.current = true
    return () => {
      drawn.current = false
      background.current?.abort()
    }
  }, [])
  const [draft, setDraft] = useState('')
  const [open, setOpen] = useState(false)
  const card = useRef<HTMLElement>(null)
  const reveal = useRef<{ trigger: HTMLButtonElement; top: number } | null>(null)
  const editorId = useId()
  useLayoutEffect(() => {
    const request = reveal.current
    reveal.current = null
    if (!open || !request) return
    // Leave the reader where they went during a delayed read, including
    // scrolling away without focusing a different control.
    const { trigger, top } = request
    if (trigger.ownerDocument.activeElement !== trigger || trigger.getBoundingClientRect().top !== top) return
    card.current?.scrollIntoView?.({ block: 'start', inline: 'nearest' })
  }, [open])
  const [busy, setBusy] = useState(false)
  const [notice, setNotice] = useState<Notice | null>(null)
  const [webhookInventory, setWebhookInventory] = useState<WebhookDeclarationInventory | null>(null)
  const [webhookInventoryState, setWebhookInventoryState] = useState<'idle' | 'loading' | 'ready' | 'error'>('idle')
  const [webhookInventoryComplete, setWebhookInventoryComplete] = useState(true)
  const [webhookInventoryError, setWebhookInventoryError] = useState<string | null>(null)
  const [webhookReloadSeq, setWebhookReloadSeq] = useState(0)
  const enabledNow = enabledToGoBy(seen === null ? null : seen.document, props.listedRevision, props.enabled)
  // The file says one thing and the server still runs by another.
  const awaitsServer = enabledNow !== props.enabled
  const dirty = open && read !== null && draft !== read.sourceText
  const [runTarget, setRunTarget] = useState('')
  const runListId = useId()
  // The run the server loader read from the file; the run of the worker record otherwise. The two differ
  // while the server has yet to apply a file that names another run.
  const declaredRun = seen === null ? null : seen.document.runId
  const runNow = declaredRun ?? props.run.applied
  const targetRun = runTarget.trim()
  const move = targetRun === '' || targetRun === runNow ? null : props.run.moveOf(targetRun, declaredRun)

  // The rack can open a broken file for manual repair. An automatic edit or
  // a settings link needs the selected installation, even after a fresh read.
  const matchesSelection = (file: DeclarationDocument, automatic = false) => {
    if (props.installationId === undefined) return !props.settingsLink
    if (file.sourcePath !== props.sourcePath) return false
    if (file.installationId !== null && file.installationId !== undefined) {
      return file.installationId === props.installationId
    }
    if (!props.settingsLink && !automatic) return true
    // A legacy server omits the ID. Only the listed revision is attributable.
    return file.installationId === undefined && file.sourceRevision === props.listedRevision
  }

  const fetchDocument = async (reason: 'refresh' | 'open' | 'edit', signal?: AbortSignal): Promise<DeclarationDocument | null> => {
    if (!drawn.current) return null
    const startEpoch = currentSessionEpoch()
    const res = await readDeclaration(props.sourcePath, signal)
    if (!drawn.current || signal?.aborted || !isEpochCurrent(startEpoch)) return null
    if (res.ok) {
      const file = res.value
      if (!matchesSelection(file, reason === 'edit')) {
        setNotice(wrongInstallation)
        return null
      }
      setNotice((current) => current === wrongInstallation ? null : current)
      return file
    }
    if (reason !== 'refresh' && res.error.kind !== 'aborted' && res.error.kind !== 'epoch_stale') {
      setNotice({ tone: 'err', text: `선언 읽기 실패: ${res.error.message}` })
    }
    return null
  }

  // The file is read when the card is drawn, and again when what is held here may no longer be the file: the list
  // shows a revision this card has not seen, or a save made from another card was answered since. After a read that
  // fails nothing is held, so the list speaks until something moves again.
  useEffect(() => {
    if (seen !== null && seen.lateSaves === props.lateSaves && seen.document.sourceRevision === props.listedRevision) return undefined
    const controller = new AbortController()
    background.current = controller
    void fetchDocument('refresh', controller.signal).then((document) => {
      if (!controller.signal.aborted) see(document)
    })
    return () => controller.abort()
  }, [props.sourcePath, props.listedRevision, props.lateSaves])

  const show = (document: DeclarationDocument) => {
    see(document)
    setRead(document)
    setDraft(document.sourceText)
    setOpen(true)
  }

  /** What this card holds of the file from now on; the open editor follows it while it holds no edit of its own. */
  const follow = (document: DeclarationDocument) => {
    if (open && !dirty) show(document)
    else see(document)
  }

  /**
   * Whether the server wrote the text. `afterConflict` is what to say when the file changed in between: the editor
   * holds a text that a new read would replace, and a change the card made for the admin holds none.
   */
  const save = async (
    from: DeclarationDocument, sourceText: string,
    afterConflict = ' 파일이 그사이 바뀌었습니다. 다시 읽으면 여기서 고친 글은 사라집니다.',
  ): Promise<boolean> => {
    if (!drawn.current) return false
    const startEpoch = currentSessionEpoch()
    const result = await writeDeclaration({ mode: 'save', from, sourceText })
    if (!isEpochCurrent(startEpoch) || result.kind === 'stale') return false
    if (result.kind === 'refused') {
      const conflict = result.error.kind === 'conflict_cas' ? afterConflict : ''
      setNotice({ tone: 'err', text: `선언 저장 실패: ${result.error.message}${conflict}` })
      return false
    }
    // A list refresh started before the receipt may still carry the previous run.
    background.current?.abort()
    if (result.kind !== 'confirmed') {
      setNotice({ tone: 'err', text: result.message })
      pushShellToast(result.message, 'info')
      props.onSaved(!drawn.current)
      return false
    }
    const unchanged = result.state === 'unchanged'
    const written = unchanged ? '파일이 이미 같은 내용입니다.' : '저장했습니다. 서버가 설정을 다시 읽으면 반영됩니다.'
    if (drawn.current) {
      // A manual edit may intentionally have changed the installation ID.
      const saved = matchesSelection(result.document) ? result.document : null
      if (saved === null) setOpen(false)
      setRead(saved)
      setDraft(saved?.sourceText ?? '')
      see(saved)
      setNotice({ tone: 'ok', text: written + (saved === null ? ' 목록에서 설치를 다시 확인하세요.' : '') })
    }
    pushShellToast(`${result.document.fileName} ${unchanged ? '변경 없음' : '저장'}`, 'success')
    props.onSaved(!drawn.current)
    return true
  }

  const during = async (work: () => Promise<void>) => {
    if (editing.current) return
    editing.current = true
    background.current?.abort()
    setBusy(true)
    setNotice(null)
    try {
      await work()
    } finally {
      editing.current = false
      setBusy(false)
    }
  }

  const openEditor = (trigger?: HTMLButtonElement) => during(async () => {
    trigger?.focus({ preventScroll: true })
    const request = trigger ? { trigger, top: trigger.getBoundingClientRect().top } : null
    const document = await fetchDocument('open')
    if (document === null) return
    reveal.current = request
    show(document)
  })

  /** The switch reads the file as it is now, so it never writes over a text this card has not seen. */
  const switchPower = () => during(async () => {
    const document = await fetchDocument('edit')
    if (document === null) return
    follow(document)
    const edited = await requestEditedText(document.sourceText, { kind: 'set_enabled', enabled: !enabledNow })
    if (!edited.ok) {
      if (edited.error.stale) return
      if (edited.error.uneditableForm) {
        show(document)
        setNotice({ tone: 'err', text: `enabled를 대신 바꾸지 못했습니다(${edited.error.message}). 아래 글에서 직접 고쳐 주세요.` })
        return
      }
      setNotice({ tone: 'err', text: `enabled를 바꾸지 못했습니다: ${edited.error.message}` })
      return
    }
    await save(document, edited.value)
  })

  /** Like the switch, the move reads the file as it is now and changes one line of it. */
  const moveRun = () => during(async () => {
    const document = await fetchDocument('edit')
    if (document === null) return
    follow(document)
    const edited = await requestEditedText(document.sourceText, { kind: 'set_run_id', runId: targetRun })
    if (!edited.ok) {
      if (edited.error.stale) return
      if (edited.error.uneditableForm) {
        show(document)
        setNotice({ tone: 'err', text: `run_id를 대신 바꾸지 못했습니다(${edited.error.message}). 아래 글에서 직접 고쳐 주세요.` })
        return
      }
      setNotice({ tone: 'err', text: `run_id를 바꾸지 못했습니다: ${edited.error.message}` })
      return
    }
    // A move the server refused keeps the name, to be sent again.
    if (await save(document, edited.value)) setRunTarget('')
  })

  // What the file says of its inputs and record grants, once this card has read the file. The worker's come from the rack.
  const fileBinding = seen === null ? null : seen.document.binding
  const inputRows = seen === null ? null : fileBinding === null ? null : inputRowsOf(fileBinding, props.inputs.workerBinding)
  const recordRows = seen === null || fileBinding === null ? null : recordRowsOf(fileBinding, props.inputs.workerBinding)
  const inputCandidates = declaredRun === null ? [] : props.inputs.candidatesOf(declaredRun)
  const inputsLocked = busy ? '요청을 처리하는 중입니다.' : dirty ? '고친 글을 먼저 저장하거나 닫아 주세요.' : null

  /**
   * Like the switch, an input change reads the file as it is now. The server changes the one entry in that text
   * and the text is saved as any other; a text the server does not edit line by line is opened to be edited by
   * hand. A change to an input the file holds is made only while the file still holds the entry the admin was
   * shown: the request names an id, and another writer may have put another input under it. Answers whether the
   * change was saved.
   */
  const changeInput = async (change: InputChange): Promise<boolean> => {
    let saved = false
    // The run the outputs on offer were read for.
    const shownRun = declaredRun
    await during(async () => {
      const document = await fetchDocument('edit')
      if (document === null) return
      follow(document)
      const recordChange = isRecordChange(change)
      const subject = recordChange ? '기록 권한' : '입력'
      if (document.binding === null) {
        setNotice({ tone: 'err', text: `서버가 지금 파일을 읽지 못해서 ${subject}을 고치지 않았습니다. 「열기」로 글을 고쳐 주세요.` })
        return
      }
      const entryMoved = (change.kind === 'replace_source' || change.kind === 'remove_source')
        ? fileEntryOf(document.binding, change.sourceId) !== change.shown
        : (change.kind === 'replace_record' || change.kind === 'remove_record')
          ? fileRecordEntryOf(document.binding, change.sourceId) !== change.shown
          : false
      // An output wire is offered for the run the file named. In another run it would join nothing.
      // Record grants and non-lane_output sources are not scoped to the run's live output candidates.
      const runMoved = isLaneOutputChange(change) && document.runId !== shownRun
      // A change to the package or another grant can alter which records a
      // quiz is about to read. Re-open the choice against the current file.
      const studyChanged = props.studyRecords && recordChange && document.sourceRevision !== seen?.document.sourceRevision
      if (entryMoved || runMoved || studyChanged) {
        setNotice({ tone: 'err', text: `파일이 그사이 바뀌어서 ${subject} ${change.sourceId}을(를) 고치지 않았습니다. 바뀐 내용을 확인하고 다시 눌러 주세요.` })
        return
      }
      const edited = await requestEditedText(document.sourceText, change)
      if (!edited.ok) {
        if (edited.error.stale) return
        if (edited.error.uneditableForm) {
          show(document)
          setNotice({ tone: 'err', text: `이 선언의 ${subject}은 여기서 대신 고치지 못합니다(${edited.error.message}). 아래 글에서 직접 고쳐 주세요.` })
          return
        }
        setNotice({ tone: 'err', text: `${subject}을 고치지 못했습니다: ${edited.error.message}` })
        return
      }
      saved = await save(document, edited.value, ' 파일이 그사이 바뀌어서 저장하지 않았습니다.')
      if (saved) return
      // The save was refused: what is shown is read again, and the change is not sent a second time.
      const now = await fetchDocument('refresh')
      if (now !== null) follow(now)
      // What the server said of the save stays; that the file could not be read again is added to it.
      else setNotice((held) => ({ tone: 'err', text: `${held === null ? '저장하지 않았습니다.' : held.text} 파일을 다시 읽지도 못했습니다. 새로고침한 뒤 다시 해 주세요.` }))
    })
    return saved
  }

  const rows = Math.min(MAX_ROWS, Math.max(MIN_ROWS, draft.split('\n').length + 1))
  const ports = (open ? read : seen?.document)?.webhookPorts
  const hasWebhooks = ports != null && ports.length > 0
  const showWebhooks = hasWebhooks || props.isWebhookPackage === true
  const guided = props.guided === true && !showWebhooks
  const heading = showWebhooks ? 'Webhook 설정' : guided ? 'Add-on 사용 설정' : '선언 파일'
  const seenRevision = seen?.document.sourceRevision ?? null
  const effectiveInstallationId = props.installationId ?? seen?.document.installationId ?? null

  useEffect(() => {
    // The panel cannot render before the selected document arrives. Starting
    // its inventory early also schedules a second read when seenRevision lands,
    // which can replace the binding between selection and confirmation.
    if (!showWebhooks || effectiveInstallationId === null || seenRevision === null) {
      setWebhookInventory(null)
      setWebhookInventoryComplete(true)
      setWebhookInventoryState('idle')
      setWebhookInventoryError(null)
      return undefined
    }
    const ctrl = new AbortController()
    const startEpoch = currentSessionEpoch()
    setWebhookInventoryState((cur) => cur === 'ready' ? 'ready' : 'loading')
    void fetchLaneAddonWebhooks(effectiveInstallationId, ctrl.signal).then((res) => {
      if (ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
      if (res.ok) {
        setWebhookInventoryComplete(res.value.complete)
        const matched = res.value.declarations.find((d) => d.installationId === effectiveInstallationId) ?? null
        setWebhookInventory(matched)
        if (matched === null) {
          setWebhookInventoryState('error')
          setWebhookInventoryError(
            res.value.complete
              ? `선언 "${effectiveInstallationId}"의 Webhook 상태를 서버 목록에서 찾지 못했습니다.`
              : `일부 Add-on 선언 파일을 읽지 못해 "${effectiveInstallationId}"의 Webhook 상태를 확인할 수 없습니다.`,
          )
          return
        }
        setWebhookInventoryState('ready')
        setWebhookInventoryError(null)
        return
      }
      if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
      setWebhookInventory(null)
      setWebhookInventoryComplete(true)
      setWebhookInventoryState('error')
      setWebhookInventoryError(res.error.message)
    })
    return () => { ctrl.abort() }
  }, [showWebhooks, effectiveInstallationId, seenRevision, props.lateSaves, webhookReloadSeq])

  const editDeclarationStructured = async (
    change: WebhookEditorChange | BindingStringChange,
    expectedSourceRevision: string,
  ): Promise<boolean> => {
    let saved = false
    await during(async () => {
      const document = await fetchDocument('edit')
      if (document === null) return
      follow(document)
      if (change.kind === 'set_binding_string') {
        if (!props.studyFileVersions || document.sourceRevision !== expectedSourceRevision
          || props.listedRevision !== expectedSourceRevision || installationVersions(document.binding) === null) {
          setNotice({ tone: 'err', text: '설치 파일이 바뀌어 저장하지 않았습니다. 목록을 새로 읽고 파일 버전을 다시 선택해 주세요.' })
          return
        }
      } else if (!webhookInventory || expectedSourceRevision !== webhookInventory.sourceRevision
        || !matchesWebhookSource(document, webhookInventory)) {
        setWebhookReloadSeq((n) => n + 1)
        setNotice({ tone: 'err', text: changedWebhookNotice(change) })
        return
      }
      const edited = await requestEditedText(document.sourceText, change)
      if (!edited.ok) {
        if (edited.error.stale) return
        if (edited.error.uneditableForm) {
          show(document)
          setNotice({ tone: 'err', text: `이 선언은 여기서 대신 고치지 못합니다(${edited.error.message}). 아래 TOML에서 직접 고쳐 주세요.` })
          return
        }
        setNotice({ tone: 'err', text: `선언을 고치지 못했습니다: ${edited.error.message}` })
        return
      }
      saved = await save(document, edited.value, ' 파일이 그사이 바뀌어서 저장하지 않았습니다.')
      if (!saved) {
        const now = await fetchDocument('refresh')
        if (now !== null) follow(now)
      }
    })
    return saved
  }

  const hideBindingSources = (webhookInventory?.forbidsBindingSources === true || props.isWebhookPackage === true)
    && inputRows !== null && inputRows.ok && inputRows.value.length === 0
  const hideBindingRecords = (webhookInventory?.forbidsBindingRecords === true || props.isWebhookPackage === true)
    && recordRows !== null && recordRows.ok && recordRows.value.length === 0
  const records = recordRows !== null && !hideBindingRecords && html`
    <${AddonRecordsSection} rows=${recordRows} locked=${inputsLocked} onChange=${changeInput} study=${props.studyRecords} />
  `
  const savedVersions = props.studyFileVersions && !hideBindingRecords ? installationVersions(fileBinding) : null

  return html`
    <section ref=${card} className="wka-card rack-declaration" aria-label=${heading} data-testid="addon-declaration">
      <div className="wka-h" style=${{ flexWrap: 'wrap' }}>
        <h3>${showWebhooks && html`<${Webhook} size=${16} aria-hidden="true" />`}${heading}</h3>
        <div style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-1)', marginInlineStart: 'auto' }}>
          <button type="button" className="btn-ghost" data-testid="addon-declaration-power" disabled=${busy || dirty}
            title=${dirty ? '고친 글을 먼저 저장하거나 닫아 주세요.' : undefined}
            onClick=${() => void switchPower()}>${enabledNow ? '끄기' : '켜기'}</button>
          <button type="button" className=${showWebhooks && !open ? 'btn-primary' : 'btn-ghost'} aria-disabled=${busy} aria-expanded=${open}
            aria-controls=${open ? editorId : undefined} onClick=${(e: SyntheticEvent<HTMLButtonElement>) => {
              if (busy) return
              if (open) { setOpen(false); setNotice(null) }
              else void openEditor(e.currentTarget)
            }}>${showWebhooks || guided ? 'TOML ' : ''}${open ? '닫기' : '열기'}</button>
        </div>
        <${AddonDeclarationRemoval} key=${JSON.stringify([props.listedRevision, props.impactTarget])}
          sourcePath=${props.sourcePath} installationId=${props.installationId ?? null} impactTarget=${props.impactTarget}
          impactKey=${props.impactKey}
          disabled=${busy || dirty} onRemoved=${() => props.onSaved(!drawn.current)} />
      </div>
      ${guided && html`<small>${enabledNow ? '끄면 설정을 남기고 실행을 멈춥니다.' : '켜면 저장된 설정으로 실행을 시작합니다.'} TOML은 설정을 직접 수정할 때 여세요.</small>`}
      ${notice !== null && html`
        <div className=${notice.tone === 'err' ? 'ap-error' : 'dtable-absent'} role=${notice.tone === 'err' ? 'alert' : 'status'}>${notice.text}</div>
      `}
      ${awaitsServer && html`
        <div className="dtable-absent" data-testid="addon-declaration-awaits-server">
          파일은 ${enabledNow ? '켜짐' : '꺼짐'}이고, 서버는 아직 ${props.enabled ? '켜짐' : '꺼짐'}으로 알고 있습니다. 서버가 설정을 다시 읽으면 바뀝니다.
        </div>
      `}
      ${!open && seen && showWebhooks && html`
        <${AddonWebhooksPanel}
          fileName=${seen.document.fileName}
          installationId=${effectiveInstallationId}
          runId=${runNow}
          inventory=${webhookInventory}
          inventoryState=${webhookInventoryState}
          inventoryComplete=${webhookInventoryComplete}
          inventoryError=${webhookInventoryError}
          lockedReason=${inputsLocked}
          onEditDeclaration=${editDeclarationStructured}
          onRefreshInventory=${() => setWebhookReloadSeq((n) => n + 1)}
          onCredentialProvisioned=${() => props.onSaved(!drawn.current)}
        />
      `}
      ${open && read !== null && html`
        <textarea id=${editorId} className="rack-declaration-text mono" aria-label="선언 TOML" spellCheck=${false} rows=${rows} readOnly=${busy}
          value=${draft} onInput=${(event: SyntheticEvent) => setDraft((event.currentTarget as HTMLTextAreaElement).value)}></textarea>
        ${read.messages.map((message, idx) => html`<div key=${idx} className="rack-reason">${message}</div>`)}
        <div className="rack-declaration-foot">
          <span className="mono">${read.fileName} · ${read.sourceRevision.slice(0, REVISION_SHOWN)}</span>
          <span style=${{ display: 'flex', gap: 'var(--sp-1)' }}>
            <button type="button" className="btn-ghost" disabled=${busy} onClick=${() => void openEditor()}>다시 불러오기</button>
            <button type="button" className="btn-primary" disabled=${busy || !dirty} onClick=${() => void during(async () => { await save(read, draft) })}>저장</button>
          </span>
        </div>
      `}
      ${props.studyRecords && records}
      ${seen && savedVersions !== null && html`
        <${StudyFileChoice} key=${seen.document.sourceRevision} revision=${seen.document.sourceRevision}
          saved=${savedVersions} active=${installationVersions(props.inputs.workerBinding)}
          locked=${inputsLocked !== null || seen.document.sourceRevision !== props.listedRevision}
          onSave=${editDeclarationStructured} />
      `}
      <${WiringOptions} guided=${guided}>
      <div className="rack-declaration-run" data-testid="addon-declaration-run">
        <span>현재 그룹 <span className="mono">${runNow ?? '기록 없음'}</span></span>
        ${runNow !== null && props.run.applied !== null && runNow !== props.run.applied && html`
          <span data-testid="addon-declaration-run-awaits-server">· 서버는 아직 <span className="mono">${props.run.applied}</span> 묶음으로 알고 있습니다</span>
        `}
        <span className="rack-declaration-run-move">
          <input type="text" list=${runListId} value=${runTarget} placeholder="옮길 묶음 이름" aria-label="옮길 묶음" disabled=${busy}
            onInput=${(event: SyntheticEvent) => setRunTarget((event.currentTarget as HTMLInputElement).value)} />
          <datalist id=${runListId}>${props.run.known.map((run) => html`<option key=${run} value=${run}></option>`)}</datalist>
          <button type="button" className="btn-ghost" data-testid="addon-declaration-move" disabled=${busy || dirty || move === null}
            title=${dirty ? '고친 글을 먼저 저장하거나 닫아 주세요.' : undefined}
            onClick=${() => void moveRun()}>묶음 옮기기</button>
        </span>
      </div>
      ${move !== null && html`
        <ul className="rack-declaration-move" data-testid="addon-declaration-move-effects">
          <li data-move="joins">${move.joins.length === 0
            ? html`<span className="mono">${targetRun}</span>은(는) 이 모듈 혼자 있는 새 묶음이 됨`
            : html`<span className="mono">${targetRun}</span>에서 <span className="mono">${move.joins.join(' ')}</span>와 같은 묶음이 됨`}</li>
          ${move.restarts && html`<li data-move="restarts">worker가 내려갔다가 새로 뜸</li>`}
          ${move.inputsLost.length > 0 && html`<li data-move="inputs_lost"><span className="mono">${move.inputsLost.join(' ')}</span>의 출력을 받는 연결이 끊김</li>`}
          ${move.inputsGained.length > 0 && html`<li data-move="inputs_gained"><span className="mono">${move.inputsGained.join(' ')}</span>의 출력을 받는 연결이 이어짐</li>`}
          ${move.readersLost.length > 0 && html`<li data-move="readers_lost"><span className="mono">${move.readersLost.join(' ')}</span>이(가) 이 모듈의 출력을 받는 연결이 끊김</li>`}
          ${move.readersGained.length > 0 && html`<li data-move="readers_gained"><span className="mono">${move.readersGained.join(' ')}</span>이(가) 이 모듈의 출력을 받는 연결이 이어짐</li>`}
          ${move.unknown.length > 0 && html`
            <li data-move="unknown"><span className="mono">${move.unknown.join(' ')}</span>와의 연결은 한쪽 묶음을 몰라 어떻게 되는지 말하지 못함</li>
          `}
          ${props.run.subscribers.length > 0 && html`
            <li data-move="subscriptions_stay">
              Keeper <span className="mono">${props.run.subscribers.join(' ')}</span>의 구독은 떠나는 묶음을 가리킨 채 남음 · 옮긴 뒤 모듈 상세의 끊긴 구독에서 옮기거나 지울 수 있음
            </li>
          `}
        </ul>
      `}
      ${seen !== null && (hideBindingSources
        ? html`<div className="rack-webhook-route-hint" data-testid="addon-binding-sources-forbidden">이 패키지는 <span className="mono">binding.sources</span> / <span className="mono">binding.records</span> 입력을 사용하지 않고 호스트 Webhook 연결과 Patchbay 케이블로 동작합니다.</div>`
        : html`<${AddonInputsSection} rows=${inputRows} candidates=${inputCandidates} visibility=${props.inputs.visibility ?? null} locked=${inputsLocked} onChange=${changeInput} />`)}
      ${!props.studyRecords && records}
      </${WiringOptions}>
    </section>
  `
}
