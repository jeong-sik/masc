/**
 * One role of a plugin. Which model each reviewer is belongs to the settings, and who is on the list of reviewers to the
 * plugin. They are saved apart, and what is written here of the list is always what was read of both.
 */

import { useRef, useState } from 'react'
import { SegmentedControl } from '../../components/primitives/segmented-control'
import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { ROUTE } from '../../routes/paths'
import { StepRefusal } from '../models/chain'
import type { Edit } from '../models/edit'
import { accountsOfJob, type ModelStep } from '../models/model-types'
import { useModels } from '../models/models-view'
import { CardNote } from '../models/save-note'
import type { Save } from '../models/saving'
import { StepChip } from '../models/step-chip'
import { draftOf, type StepDraft } from '../models/step-draft'
import { StepEditor } from '../models/step-editor'
import { counted, say } from '../models/words'
import { jobNamed, leavesList, seatWords, setReviewers, stepsOfJob, stopsWords, troubleAfter, type Seat } from './addon-role-edit'
import { assignTeams, followSave } from './addon-role-lists'
import { isApart, takesPictures, teamKey, teamOf, teamsOf, unfitOf, unfitWords, votersOf, type ReviewPanel, type ReviewRole, type Team } from './addon-role-plan'
import { jobOf, type Owner, type RoleReading } from './addon-role-store'

interface RoleCardProps {
  readonly role: ReviewRole
  readonly owner: Owner
  readonly reading: RoleReading
  /** What there is to wait for before the list can be told, or `null`. */
  readonly waits: string | null
  /** Why the plugin did not write the last one down. */
  readonly trouble: string | null
  /** Who a person picked, or else who is on the list. */
  readonly team: Team
  readonly onPick: (team: Team) => void
}

/** Who one reviewer is, and the choice of another model for it. */
function Reviewer({ seat, owner, reading, team }: Pick<RoleCardProps, 'owner' | 'reading' | 'team'> & { readonly seat: Seat }) {
  const { stored, shown } = useModels()
  /** The models as they were when the editor was opened. */
  const [was, setWas] = useState<readonly StepDraft[] | null>(null)
  const button = useRef<HTMLElement | null>(null)
  const register = (element: HTMLElement | null) => { button.current = element }
  const { role, index, job: name } = seat
  const { panel } = reading
  /** Who is on the list, or is to be while the plugin cannot read it. */
  const { size } = panel.unreadable ? team : teamOf(panel, role)
  const job = jobNamed(shown, name)
  const steps = stepsOfJob(shown, name)
  const who = resolveCopy(seatWords(seat))
  const isListed = index < size
  const isOpen = was !== null
  const toggle = () => setWas(isOpen ? null : stepsOfJob(stored, name).map((step) => draftOf(stored, step)))
  const close = () => {
    setWas(null)
    button.current?.focus({ preventScroll: true })
  }
  /** The step with what is wrong with it, also where the server calls it and says that it cannot review. */
  const refused = (step: ModelStep): ModelStep => {
    const unfit = unfitOf(reading, step, accountsOfJob(stored, step.service, step.ownAccounts).map(({ name: account }) => account))
    return step.refusal || unfit === null ? step : { ...step, refusal: resolveCopy(unfitWords(unfit)) }
  }
  const reach = (edit: Edit | null) => {
    if (edit?.gone) return resolveCopy(edit.gone)
    if (!isListed) return say('이 인원으로 배정해야 이 모델이 검수합니다.', 'It reviews once it is assigned.')
    if (panel.unreadable) return say('명단을 배정해야 검수를 시작합니다.', 'Reviews start once the reviewers are assigned.')
    const next = say('다음 검수부터 이 모델을 부릅니다.', 'Called from the next review on.')
    const listed = panel.plan[role.id]?.[index]
    if (!listed) return next
    const why = troubleAfter(edit, stored, reading, [seat], { role, team: teamOf(panel, role) })
    if (why !== null) return `${say('이대로 저장하면 이 역할의 검수가 멈춥니다.', 'Saved like this, the reviews of this role stop.')} ${why}`
    return leavesList(edit, stored, seat, listed) ? `${next} ${stopsWords()}` : next
  }
  return html`
    <li>
      ${job?.enabled === false
        ? html`<p className="mdl-hint">${say(`${index + 1}번 검수자는 꺼 두었습니다.`, `Reviewer ${index + 1} is turned off.`)} <a href=${`#${ROUTE.models}?job=${encodeURIComponent(name)}`}>${say('모델 화면의 「내부 작업」에서 켜세요.', 'Turn it on under Internal jobs of the Models screen.')}</a></p>`
        : steps.length === 0
          ? html`
            <span className="mdl-hint">${job?.followsDefault ? say('기본 순서를 따릅니다.', 'Follows the default order.') : say('아직 모델이 없습니다.', 'No model yet.')}</span>
            <button
              ref=${register} type="button" className="btn-ghost btn-sm" aria-expanded=${isOpen ? 'true' : 'false'}
              aria-label=${say(`${who} 모델 고르기`, `Choose a model: ${who}`)} onClick=${toggle}
            >${say('모델 고르기', 'Choose a model')}</button>
          `
          : html`<ol className="mdl-chain" aria-label=${who}>
            ${steps.map((step, at) => html`<li key=${at}><${StepChip}
              step=${step} place=${null} answering=${null} isOpen=${isOpen} onOpen=${toggle} register=${at === 0 ? register : () => {}}
            /></li>`)}
          </ol>`}
      ${!isListed && steps.length > 0 && html`<span className="mdl-hint">${say('명단에는 없습니다.', 'Not on the list.')}</span>`}
      ${!isOpen && steps.map((step, at) => html`<${StepRefusal} key=${at} step=${refused(step)} number=${steps.length > 1 ? at + 1 : null} />`)}
      ${!isOpen && html`<${CardNote} spot=${`job ${name}`} />`}
      ${isOpen && html`
        <${StepEditor}
          label=${who} first=${was} many=${was.length > 1}
          caller=${{ kind: 'job', name }} uses=${takesPictures(role) ? ['job', 'reads_images'] : ['job']}
          reach=${(_at: number, _isShared: boolean, edit: Edit | null) => reach(edit)}
          saveLabel=${say('저장', 'Save')}
          edit=${(drafts: readonly StepDraft[]) => setReviewers(stored, reading, [seat], drafts)}
          onSave=${(edit: Edit, save: Save) => {
            followSave(edit, owner, [seat])
            save(edit, close)
          }}
          onClose=${close}
        />
      `}
    </li>
  `
}

const teamWords = ({ size, pinned }: Team): string =>
  (pinned ? say('1명, 모델 고정', 'One, pinned') : size === 1 ? say('1명', 'One') : say(`${size}명 모두 통과`, `All ${size}`))

/** What the plugin wrote down, against what the server calls now. */
function listWords(role: ReviewRole, { size, pinned }: Team, isAway: boolean): string {
  const most = role.seats.length
  if (size > most) {
    return `${say(`검수자 ${size}명 가운데 ${most}명만 이 설치에서 허용됩니다.`, `This installation allows ${most} of the ${counted(size, 'reviewer')}.`)}${most === 0 ? say(' Add-on 설치 설정에서 이 역할을 허용하세요.', ' Allow the role in the settings of the installation.') : ''}`
  }
  if (isAway) return say('모델이 바뀌어 검수가 멈춰 있습니다.', 'The models have changed, and the reviews of this role wait.')
  if (pinned) return say('이 모델로 고정했습니다. 다른 모델은 이 역할을 검수하지 않습니다.', 'Pinned. No other model reviews in this role.')
  return size > 1
    ? say(`검수자 ${size}명을 정했습니다. 모두 통과시켜야 다음으로 넘어갑니다.`, `${counted(size, 'reviewer')}. All of them have to pass it before it goes on.`)
    : say('검수할 때마다 1번 검수자의 지금 모델을 부릅니다.', 'Every review calls the model the first reviewer has at that time.')
}

function TeamPick({ role, panel, team, onPick }: Pick<RoleCardProps, 'role' | 'team' | 'onPick'> & { readonly panel: ReviewPanel }) {
  const teams = teamsOf(panel, role)
  return html`<${SegmentedControl}
    className="mdl-choices" ariaLabel=${say(`${role.title} 인원`, `How many review: ${role.title}`)} value=${teamKey(team)}
    options=${teams.map((entry) => ({ value: teamKey(entry), label: teamWords(entry) }))}
    onChange=${(key: string) => {
      const picked = teams.find((entry) => teamKey(entry) === key)
      if (picked) onPick(picked)
    }}
  />`
}

/** The list of reviewers: what the plugin has, and the one button that has it write down another. */
function List({ role, owner, reading, waits, trouble, team, onPick }: RoleCardProps) {
  const { panel, admitted } = reading
  const saved = teamOf(panel, role)
  const written = panel.plan[role.id]
  const isAway = written !== undefined && isApart(written, admitted)
  const isOther = teamKey(team) !== teamKey(saved)
  const voters = votersOf(role, team, reading)
  const canAssign = waits === null && (isOther || isAway) && voters.ok
  if (teamsOf(panel, role).length < 2 && !written) return null
  return html`
    <p role="status" className=${waits === null && (isAway || saved.size > role.seats.length) ? 'arp-warning' : 'mdl-hint'}>${waits ?? listWords(role, saved, isAway)}</p>
    <div className="arp-line">
      <${TeamPick} role=${role} panel=${panel} team=${team} onPick=${onPick} />
      <button
        type="button" className="btn-ghost btn-sm" aria-disabled=${!canAssign}
        onClick=${() => { if (canAssign) assignTeams(owner, reading, [[role, team]]) }}
        aria-label=${say(`${role.title} 지금 모델로 배정`, `Assign the current models: ${role.title}`)}
      >${say('지금 모델로 배정', 'Assign the current models')}</button>
    </div>
    ${(isOther || isAway) && html`<p className="mdl-hint">${voters.ok
      ? `${say('다음 검수부터 이 명단으로 검수합니다.', 'It holds from the next review on.')} ${isAway
        ? say('멈춘 의뢰는 배정한 뒤 다시 여세요.', 'Reopen the commissions that stopped once it is assigned.')
        : say('이미 시작한 검수는 시작할 때의 명단으로 끝냅니다.', 'One under way ends with the list it began with.')}`
      : voters.error}</p>`}
    ${trouble !== null && (isOther || isAway) && html`<p role="alert" className="arp-warning">${trouble}</p>`}
  `
}

/** How many review, while the lists of all roles are to be written anew in one go. */
function ListAnew({ role, reading, team, onPick }: RoleCardProps) {
  const voters = votersOf(role, team, reading)
  return html`
    ${teamsOf(reading.panel, role).length > 1 && html`<div className="arp-line"><${TeamPick} role=${role} panel=${reading.panel} team=${team} onPick=${onPick} /></div>`}
    ${!voters.ok && html`<p className="mdl-hint">${voters.error}</p>`}
  `
}

export function RoleCard(props: RoleCardProps) {
  const { role, owner, reading, team } = props
  const { stored } = useModels()
  const jobs = role.seats.map((seat) => jobOf(owner.target, seat))
  const firstJob = jobOf(owner.target, role.id)
  const withModel = jobs.flatMap((job, index) => (stepsOfJob(stored, job).length > 0 ? [index + 1] : []))
  const rows = jobs.slice(0, Math.max(1, team.size, ...withModel))
  return html`
    <section className="arp-role" aria-label=${role.title} data-testid="addon-role">
      <h4>${role.title}${role.images !== null && html`<span className="ap-badge">${role.images ? say('그림', 'Images') : say('글', 'Text')}</span>`}</h4>
      <p>${role.task}</p>
      <ol className="arp-voters">
        ${rows.map((job, index) => html`<${Reviewer} key=${job} seat=${{ role, index, job, firstJob }} owner=${owner} reading=${reading} team=${team} />`)}
      </ol>
      <${reading.panel.unreadable ? ListAnew : List} ...${props} />
      ${role.limited && role.seats.length > 0 && html`<p className="mdl-hint">${say('검수자를 더 두려면 Add-on 설치 설정에서 출력을 더 허용하세요.', 'To add more reviewers, allow more outputs in the settings of the installation.')}</p>`}
    </section>
  `
}
