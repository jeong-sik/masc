import { cleanup, render, screen } from '@testing-library/react'
import { afterEach, expect, it } from 'vitest'
import { html } from '../../lib/html'
import { glm, makeAccount, makeExample } from '../../test-support/model-settings'
import { setAccount } from './account-edits'
import { addSteps } from './chain-edits'
import type { Edit } from './edit'
import { entriesOn, withEdits, type Entry } from './entries'
import { Foot } from './foot'
import { ModelsContext, type ModelsView } from './models-view'
import { newOrder, setContextCap } from './order-edits'
import { replaceModel } from './replace-edit'
import { draftOf } from './step-draft'
import { assignKeepers, useAsSpare } from './who-uses-edits'

afterEach(cleanup)

const stored = makeExample()
const draft = draftOf(stored, glm)
const toMain = addSteps({ kind: 'order', name: 'main' }, [draft])

it.each<[string, Edit, boolean, boolean]>([
  ['the limit for all orders', setContextCap(20_000), false, true],
  ['a Keeper that was moved', assignKeepers(['reviewer'], 'main'), false, true],
  ['the spare order', useAsSpare('review'), false, true],
  ['a model that was replaced, once the dialog is closed', replaceModel({ service: 'glm', model: 'glm' }, { ...draft, model: 'flash' }, {}), false, true],
  // What stands on the screen for these says it itself.
  ['a model that is being replaced', replaceModel({ service: 'glm', model: 'glm' }, { ...draft, model: 'flash' }, {}), true, false],
  ['the steps of an order', toMain, false, false],
  ['an account', setAccount(makeAccount('a', 0), { kind: 'label', label: 'work' }), false, false],
  ['an order that is there no more', addSteps({ kind: 'order', name: 'gone' }, [draft]), false, true],
  // The form of the new order is opened again.
  ['a new order whose name somebody else has', newOrder(stored, { name: 'review', drafts: [draft], everybody: false }), false, false],
])('says at the foot of the screen what became of %s: %#', (_, edit, isReplacing, isSaid) => {
  const line: readonly Entry[] = [{ id: 1, edit, state: { kind: 'failed', message: 'network' }, ground: {}, lost: null, seen: [] }]
  const view: ModelsView = {
    stored, shown: withEdits(stored, line), entries: entriesOn(stored, line), now: 0, mayChange: true, editable: true, onNavigate: () => {},
  }
  render(html`<${ModelsContext.Provider} value=${view}><${Foot} isReplacing=${isReplacing} /><//>`)
  expect(screen.queryAllByTestId('models-entry-note')).toHaveLength(isSaid ? 1 : 0)
})
