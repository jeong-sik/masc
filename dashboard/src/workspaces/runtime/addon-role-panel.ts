/**
 * Who reviews in the roles of a plugin. The models are saved on the line of the Models screen, like those of any other
 * internal job. The list of reviewers is the plugin's own: it follows those models, and one button for each role has the
 * plugin write another one down.
 */

import { useEffect, useId, useRef, useState } from 'react'
import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { ModelParts } from '../keepers/model-parts'
import { Blocked, Banner } from '../models/blocked'
import type { Edit } from '../models/edit'
import { modelsRead } from '../models/models-read'
import { useModels } from '../models/models-view'
import type { Save } from '../models/saving'
import type { StepDraft } from '../models/step-draft'
import { StepEditor } from '../models/step-editor'
import { UndoBar } from '../models/undo-bar'
import { say } from '../models/words'
import { AddonPatchTargets } from './addon-patch-targets'
import type { RackModule } from './addon-rack'
import { RoleCard } from './addon-role-card'
import { jobNamed, leavesList, setReviewers, stepsOfJob, stopsWords, troubleAfter, type Seat } from './addon-role-edit'
import { assignTeams, followSave, lastSent, troubleOf } from './addon-role-lists'
import { isBound, takesPictures, teamKey, teamOf, votersOf, wordsOf, type ReviewRole, type Team } from './addon-role-plan'
import { currentAdmin, jobOf, loadOutputLabels, loadRoles, roleTarget, type Owner, type RoleReading, type RoleTarget } from './addon-role-store'
import './addon-role-panel.css'

interface Props { readonly module: RackModule; readonly epoch: number; readonly expanded: boolean }

export function AddonRolePatch(props: Props) {
  const target = roleTarget(props.module)
  if (!currentAdmin(props.epoch)) return null
  if (!target) return html`<${AddonPatchTargets} module=${props.module} />`
  return html`<${RolePanel} key=${JSON.stringify([props.epoch, target.key])} ...${props} target=${target} />`
}

/** One model for the first reviewer of every role, in one save. Whoever reviews beside it stays. */
function EveryRole({ owner, reading }: { readonly owner: Owner; readonly reading: RoleReading }) {
  const { panel } = reading
  const { stored } = useModels()
  const [isOpen, setIsOpen] = useState(false)
  const button = useRef<HTMLButtonElement | null>(null)
  const seats = panel.roles.flatMap((role): readonly Seat[] => {
    const job = jobOf(owner.target, role.id)
    return role.seats.length === 0 || jobNamed(stored, job)?.enabled === false ? []
      : [{ role, index: 0, job, firstJob: job }]
  })
  const [first, second] = seats
  if (!first || !second) return null
  const titles = (some: readonly Seat[]) => some.map(({ role }) => role.title).join(', ')
  const label = say('모든 역할의 첫 모델을 한 번에 고르기', 'Choose the first model of every role')
  const reach = (edit: Edit | null) => {
    if (edit?.gone) return resolveCopy(edit.gone)
    const first = say(`역할 ${seats.length}개의 첫 검수자가 됩니다: ${titles(seats)}.`, `Becomes the first reviewer of ${seats.length} roles: ${titles(seats)}.`)
    const held = seats.flatMap((seat) => {
      const [listed] = panel.plan[seat.role.id] ?? []
      return listed ? [{ seat, listed, why: troubleAfter(edit, stored, reading, seats, { role: seat.role, team: teamOf(panel, seat.role) }) }] : []
    })
    const stopped = held.filter(({ seat, listed, why }) => why === null && leavesList(edit, stored, seat, listed)).map(({ seat }) => seat)
    const troubles = held.flatMap(({ seat: { role }, why }) => (why === null ? []
      : [`${say(`이대로 저장하면 「${role.title}」 역할의 검수가 멈춥니다.`, `Saved like this, the reviews of “${role.title}” stop.`)} ${why}`]))
    return [first, ...(stopped.length > 0 ? [`${titles(stopped)}: ${stopsWords()}`] : []), ...troubles].join(' ')
  }
  const close = () => {
    setIsOpen(false)
    button.current?.focus({ preventScroll: true })
  }
  return html`
    <button ref=${button} type="button" className="btn-ghost btn-sm arp-every" aria-expanded=${isOpen ? 'true' : 'false'} onClick=${() => setIsOpen(!isOpen)}>${label}</button>
    ${isOpen && html`
      <${StepEditor}
        label=${label} first=${[]} many=${false} caller=${{ kind: 'job', name: first.job }}
        uses=${seats.some(({ role }) => takesPictures(role)) ? ['job', 'reads_images'] : ['job']}
        reach=${(_at: number, _isShared: boolean, edit: Edit | null) => reach(edit)}
        saveLabel=${say('저장', 'Save')}
        edit=${(drafts: readonly StepDraft[]) => setReviewers(stored, reading, seats, drafts)}
        onSave=${(edit: Edit, save: Save) => {
          followSave(edit, owner, seats)
          save(edit, close)
        }}
        onClose=${close}
      />
    `}
  `
}

/** The plugin cannot read its lists, so they are written anew for every role in one go. */
function AssignAll({ owner, reading, waits, trouble, teams }: {
  readonly owner: Owner
  readonly reading: RoleReading
  readonly waits: string | null
  readonly trouble: string | null
  readonly teams: readonly (readonly [ReviewRole, Team])[]
}) {
  const canAssign = waits === null && teams.every(([role, team]) => votersOf(role, team, reading).ok)
  return html`
    <p role="alert" className="arp-warning">${say(
      '플러그인이 저장해 둔 검수자 명단을 읽지 못해 검수를 시작하지 않습니다. 역할마다 인원과 모델 고정을 다시 정하고 배정하세요. 멈춘 의뢰는 그 뒤에 다시 여세요.',
      'The plugin cannot read the reviewers it has saved, and starts no review. Set how many review in each role and whether one is pinned, and assign them. Then reopen the commissions that stopped.',
    )}</p>
    ${trouble !== null && html`<p role="alert" className="arp-warning">${trouble}</p>`}
    <div className="arp-line">
      <button
        type="button" className="btn-ghost btn-sm" aria-disabled=${!canAssign}
        onClick=${() => { if (canAssign) assignTeams(owner, reading, teams) }}
      >${say('모든 역할을 이 인원으로 배정', 'Assign every role like this')}</button>
      ${waits !== null && html`<span role="status" className="mdl-hint">${waits}</span>`}
    </div>
  `
}

function Roles({ target, epoch, onRead }: Omit<Props, 'module' | 'expanded'> & {
  readonly target: RoleTarget
  readonly onRead: (outputs: ReadonlyMap<string, string>) => void
}) {
  const { stored } = useModels()
  const sent = lastSent.value.get(target.installationId)
  const [round, setRound] = useState(0)
  /** What the server calls for the roles moves with the settings, whoever changes them. */
  const asOf = `${round} ${sent?.round} ${stored.revision}`
  const [read, setRead] = useState<{ readonly reading: RoleReading; readonly asOf: string } | null>(null)
  const [trouble, setTrouble] = useState<string | null>(null)
  /** How many a person picked for a role. */
  const [picks, setPicks] = useState<ReadonlyMap<string, Team>>(new Map())
  useEffect(() => {
    let isLeft = false
    const isOver = () => isLeft || !currentAdmin(epoch)
    setTrouble(null)
    loadRoles({ target, epoch }).then((reading) => {
      if (isOver()) return
      setRead({ reading, asOf })
      onRead(reading.panel.outputs)
    }, (error: unknown) => { if (!isOver()) setTrouble(wordsOf(error)) })
    return () => { isLeft = true }
  }, [asOf])

  const readAgain = trouble !== null && html`<${Banner} text=${trouble} action=${say('다시 읽기', 'Read again')} onAct=${() => setRound(round + 1)} />`
  if (!read) return readAgain || html`<p role="status">${say('검수 역할을 읽는 중입니다.', 'Reading the roles.')}</p>`

  const { reading } = read
  const { panel } = reading
  const owner = { target, epoch }
  // Once the plugin has it, it is no choice any more.
  const open = new Map(panel.roles.flatMap((role) => {
    const pick = picks.get(role.id)
    const isWritten = pick !== undefined && !panel.unreadable && teamKey(pick) === teamKey(teamOf(panel, role))
    return pick === undefined || isWritten ? [] : [[role.id, pick] as const]
  }))
  if (open.size < picks.size) setPicks(open)
  /** Nobody can read how many there were, so it begins with as many as have a model of their own. */
  const withModels = ({ seats }: ReviewRole): Team => {
    const without = seats.findIndex((seat) => stepsOfJob(stored, jobOf(target, seat)).length === 0)
    return { size: Math.max(1, without < 0 ? seats.length : without), pinned: false }
  }
  const teamFor = (role: ReviewRole): Team => open.get(role.id) ?? (panel.unreadable ? withModels(role) : teamOf(panel, role))
  // A list follows a save only where the plugin holds the role to one.
  const out = sent?.out ?? null
  const isAssigned = (role: ReviewRole) => out !== null && out.roles.includes(role.id) && (out.isAsked || isBound(teamOf(panel, role)))
  const isAssigning = panel.roles.some(isAssigned)
  const waits = isAssigning ? say('다른 역할의 검수자를 배정하는 중입니다.', 'Assigning the reviewers of another role.')
    : trouble !== null ? say('명단을 읽지 못했습니다.', 'Could not read the list.')
    : out !== null || read.asOf !== asOf ? say('명단을 읽는 중입니다.', 'Reading the list.')
    : null
  return html`
    <${Blocked} />
    ${readAgain}
    ${panel.unreadable && html`<${AssignAll}
      owner=${owner} reading=${reading} teams=${panel.roles.map((role) => [role, teamFor(role)] as const)}
      waits=${isAssigning ? say('검수자를 배정하는 중입니다.', 'Assigning the reviewers.') : waits}
      trouble=${panel.roles.map((role) => troubleOf(sent, panel, role)).find((why) => why !== null) ?? null}
    />`}
    <${EveryRole} owner=${owner} reading=${reading} />
    ${panel.roles.map((role) => html`<${RoleCard}
      key=${role.id} role=${role} owner=${owner} reading=${reading} trouble=${troubleOf(sent, panel, role)}
      team=${teamFor(role)} onPick=${(team: Team) => setPicks(new Map(open).set(role.id, team))}
      waits=${isAssigned(role) ? say('검수자를 배정하는 중입니다.', 'Assigning the reviewers.') : waits}
    />`)}
    <p className="mdl-hint">${say(
      '저장해도 의뢰가 시작되지는 않습니다. 검수할 때 자료가 모델마다 전송되고 한도나 요금이 듭니다.',
      'Saving starts no commission. Each review sends the material to every one of its models, and uses their limits or costs money.',
    )}</p>
    ${!isAssigning && html`<${UndoBar} />`}
  `
}

function withoutSettings(trouble: string | null) {
  return trouble === null
    ? html`<p role="status">${say('모델 설정을 읽는 중입니다.', 'Reading the model settings.')}</p>`
    : html`<${Banner}
        text=${`${say('모델 설정을 읽지 못했습니다.', 'Could not read the model settings.')} ${trouble}`.trim()}
        action=${say('다시 읽기', 'Read again')} onAct=${() => { void modelsRead.refresh('manual') }}
      />`
}

function RolePanel({ module, epoch, expanded, target }: Props & { readonly target: RoleTarget }) {
  const id = useId()
  const [isOpen, setIsOpen] = useState(expanded)
  const [outputs, setOutputs] = useState<ReadonlyMap<string, string>>()
  const isAsking = useRef(false)
  useEffect(() => { if (expanded) setIsOpen(true) }, [expanded])
  /** The names of the signals, for the connections below, while the roles themselves are not open. */
  const nameOutputs = async () => {
    if (outputs || isAsking.current || !currentAdmin(epoch)) return
    isAsking.current = true
    try {
      setOutputs(await loadOutputLabels({ target, epoch }))
    } catch {
      // An older plugin names none, and the connections go by the ids of the signals.
    } finally {
      isAsking.current = false
    }
  }
  return html`
    <section className="arp-panel" aria-label=${say('역할별 모델', 'Models by role')}>
      <button type="button" className="arp-open" aria-expanded=${isOpen ? 'true' : 'false'} aria-controls=${id} onClick=${() => setIsOpen(!isOpen)}>
        <span>${say('모델 배정', 'Models')}</span>
        <small>${say('역할마다 어느 모델이 검수하는지 정합니다', 'Which model reviews in each role')}</small>
        <span aria-hidden="true">${isOpen ? '−' : '+'}</span>
      </button>
      ${isOpen && html`
        <div id=${id} className="arp-body kp-models">
          <${ModelParts} without=${withoutSettings}><${Roles} target=${target} epoch=${epoch} onRead=${setOutputs} /><//>
        </div>
      `}
    </section>
    <${AddonPatchTargets} module=${module} outputLabels=${outputs} onOpen=${() => void nameOutputs()} />
  `
}
