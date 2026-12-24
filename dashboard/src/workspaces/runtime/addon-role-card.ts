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
import { jobNamed, seatWords, setReviewers, stepsOfJob, troubleAfter, withAccountsOn, type Seat } from './addon-role-edit'
import { followSave, sendLists } from './addon-role-lists'
import { isApart, isBound, RoleError, takesPictures, teamOf, teamsOf, unfitOf, unfitWords, votersOf, type Called, type ReviewRole, type Team } from './addon-role-plan'
import { jobOf, loadCalled, type Owner, type RoleReading } from './addon-role-store'

interface RoleCardProps {
  readonly role: ReviewRole
  readonly owner: Owner
  readonly reading: RoleReading
  /** What there is to wait for before the list can be told, or `null`. */
  readonly waits: string | null
  /** Why the plugin did not write the last one down. */
  readonly trouble: string | null
}

/** Who one reviewer is, and the choice of another model for it. */
function Reviewer({ seat, owner, saved, called }: {
  readonly seat: Seat
  readonly owner: Owner
  readonly saved: Team
  readonly called: Called
}) {
  const { stored, shown } = useModels()
  /** The models as they were when the editor was opened. */
  const [was, setWas] = useState<readonly StepDraft[] | null>(null)
  const button = useRef<HTMLElement | null>(null)
  const register = (element: HTMLElement | null) => { button.current = element }
  const { role, index, job: name } = seat
  const job = jobNamed(shown, name)
  const steps = stepsOfJob(shown, name)
  const who = resolveCopy(seatWords(seat))
  const isListed = index < saved.size
  const isOpen = was !== null
  const toggle = () => setWas(isOpen ? null : stepsOfJob(stored, name).map((step) => draftOf(stored, step)))
  const close = () => {
    setWas(null)
    button.current?.focus({ preventScroll: true })
  }
  /** The step with what is wrong with it, also where the server calls it and says that it cannot review. */
  const refused = (step: ModelStep): ModelStep => {
    const unfit = unfitOf(called, step, accountsOfJob(stored, step.service, step.ownAccounts).map(({ name: account }) => account))
    return step.refusal || unfit === null ? step : { ...step, refusal: resolveCopy(unfitWords(unfit)) }
  }
  const reach = (edit: Edit | null) => {
    if (edit?.gone) return resolveCopy(edit.gone)
    if (!isListed) return say('아래에서 이 인원으로 배정해야 이 모델이 검수합니다.', 'It reviews once it is assigned below.')
    if (!isBound(saved)) return say('다음 검수부터 이 모델을 부릅니다.', 'Called from the next review on.')
    const why = troubleAfter(edit, stored, called, [seat], { role, team: saved })
    return `${say('모델이나 계정이 바뀌면 진행 중인 검수가 멈춥니다.', 'Another model or account stops the reviews under way.')} ${why === null
      ? say('새 의뢰는 바뀐 모델이 검수합니다.', 'New commissions are reviewed by it.')
      : `${say('이대로 저장하면 새 의뢰도 검수하지 못합니다.', 'Saved like this, new commissions are not reviewed either.')} ${why}`}`
  }
  return html`
    <li>
      ${job?.enabled === false
        ? html`<p className="mdl-hint">${say(`${index + 1}번 검수자는 꺼 두었습니다.`, `Reviewer ${index + 1} is turned off.`)} <a href=${`#${ROUTE.models}`}>${say('모델 화면의 「내부 작업」에서 켜세요.', 'Turn it on under Internal jobs of the Models screen.')}</a></p>`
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
          edit=${(drafts: readonly StepDraft[]) => setReviewers(stored, called, [seat], drafts)}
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

const keyOf = ({ size, pinned }: Team): string => (pinned ? 'pinned' : String(size))
const teamWords = ({ size, pinned }: Team): string =>
  (pinned ? say('1명, 모델 고정', 'One, pinned') : size === 1 ? say('1명', 'One') : say(`${size}명 모두 통과`, `All ${size}`))

/** What the plugin wrote down, against what the server calls now. */
function listWords(role: ReviewRole, { size, pinned }: Team, isAway: boolean): string {
  const most = role.seats.length
  if (size > most) {
    return `${say(`검수자 ${size}명 가운데 ${most}명만 이 설치에서 허용됩니다.`, `This installation allows ${most} of the ${counted(size, 'reviewer')}.`)}${most === 0 ? say(' 플러그인 설치 설정에서 이 역할을 허용하세요.', ' Allow the role in the settings of the installation.') : ''}`
  }
  if (isAway) return say('모델이 바뀌어 검수가 멈춰 있습니다.', 'The models have changed, and the reviews of this role wait.')
  if (pinned) return say('이 모델로 고정했습니다. 의뢰마다 처음 모델이 끝까지 검수합니다.', 'Pinned. Each commission is reviewed by the model it began with.')
  return size > 1
    ? say(`검수자 ${size}명을 정했습니다. 모두 통과시켜야 다음으로 넘어갑니다.`, `${counted(size, 'reviewer')}. All of them have to pass it before it goes on.`)
    : say('검수할 때마다 1번 검수자의 지금 모델을 부릅니다.', 'Every review calls the model the first reviewer has at that time.')
}

/** The list of reviewers: what the plugin has, and the one button that has it write down another. */
function List({ role, owner, reading, waits, trouble, team, onPick }: RoleCardProps & {
  readonly team: Team
  readonly onPick: (team: Team | null) => void
}) {
  const { panel, admitted } = reading
  const saved = teamOf(panel, role)
  const teams = teamsOf(panel, role)
  const written = panel.plan[role.id]
  const isAway = written !== undefined && isApart(written, admitted)
  const isOther = keyOf(team) !== keyOf(saved)
  const voters = votersOf(role, team, reading)
  const canAssign = waits === null && (isOther || isAway) && voters.ok
  // The models are read once more, and the list is refused when somebody changed it since it was shown here.
  const assign = () => {
    if (canAssign) sendLists(owner, { roles: [role.id], isAsked: true }, async () => {
      const now = votersOf(role, team, await loadCalled(owner.target))
      if (!now.ok) throw new RoleError(now.error)
      return { reading, voters: new Map([[role.id, now.value]]) }
    })
  }
  if (teams.length < 2 && !written) return null
  return html`
    <p role="status" className=${waits === null && (isAway || saved.size > role.seats.length) ? 'arp-warning' : 'mdl-hint'}>${waits ?? listWords(role, saved, isAway)}</p>
    <div className="arp-line">
      <${SegmentedControl}
        className="mdl-choices" ariaLabel=${say(`${role.title} 인원`, `How many review: ${role.title}`)} value=${keyOf(team)}
        options=${teams.map((entry) => ({ value: keyOf(entry), label: teamWords(entry) }))}
        onChange=${(key: string) => onPick(teams.find((entry) => keyOf(entry) === key) ?? null)}
      />
      <button
        type="button" className="btn-ghost btn-sm" aria-disabled=${!canAssign} onClick=${assign}
        aria-label=${say(`${role.title} 지금 모델로 배정`, `Assign the current models: ${role.title}`)}
      >${say('지금 모델로 배정', 'Assign the current models')}</button>
    </div>
    ${(isOther || isAway) && html`<p className="mdl-hint">${voters.ok
      ? `${say('새 의뢰부터 이 명단으로 검수합니다.', 'It holds for new commissions.')} ${isAway
        ? say('이미 시작한 의뢰는 처음 모델을 되돌려야 이어집니다.', 'One under way goes on only with the models it began with.')
        : say('이미 시작한 의뢰는 처음 명단대로 검수합니다.', 'One under way keeps the list it began with.')}`
      : voters.error}</p>`}
    ${trouble !== null && (isOther || isAway) && html`<p role="alert" className="arp-warning">${trouble}</p>`}
  `
}

export function RoleCard(props: RoleCardProps) {
  const { role, owner, reading } = props
  const { stored } = useModels()
  const [picked, setPicked] = useState<Team | null>(null)
  const saved = teamOf(reading.panel, role)
  // Once the plugin has it, it is no choice any more.
  if (picked && keyOf(picked) === keyOf(saved)) setPicked(null)
  const team = picked ?? saved
  const jobs = role.seats.map((seat) => jobOf(owner.target, seat))
  const firstJob = jobOf(owner.target, role.id)
  const withModel = jobs.flatMap((job, index) => (stepsOfJob(stored, job).length > 0 ? [index + 1] : []))
  const rows = jobs.slice(0, Math.max(1, team.size, ...withModel))
  const isLoose = isBound(team) && rows.slice(0, team.size).some((job) => stepsOfJob(stored, job).some((step) => {
    const draft = draftOf(stored, step)
    return withAccountsOn(stored, draft) !== draft
  }))
  return html`
    <section className="arp-role" aria-label=${role.title} data-testid="addon-role">
      <h4>${role.title}${role.images !== null && html`<span className="ap-badge">${role.images ? say('그림', 'Images') : say('글', 'Text')}</span>`}</h4>
      <p>${role.task}</p>
      <ol className="arp-voters">
        ${rows.map((job, index) => html`<${Reviewer} key=${job} seat=${{ role, index, job, firstJob, isHeld: index > 0 || isBound(team) }} owner=${owner} saved=${saved} called=${reading} />`)}
      </ol>
      <${List} ...${props} team=${team} onPick=${setPicked} />
      ${isLoose && html`<p className="mdl-hint">${say(
        '계정을 새로 연결하거나 켜면 검수가 멈춥니다. 위에서 모델을 다시 저장하면 지금 켜진 계정만 부릅니다.',
        'An account that is connected or turned on later stops the reviews. Save the model again above, and it calls only the accounts that are on now.',
      )}</p>`}
      ${role.limited && role.seats.length > 0 && html`<p className="mdl-hint">${say('검수자를 더 두려면 플러그인 설치 설정에서 출력을 더 허용하세요.', 'To add more reviewers, allow more outputs in the settings of the installation.')}</p>`}
    </section>
  `
}
