import { expect, it } from 'vitest'
import type { PatchbayAddonPort } from '../../patchbay/patchbay-model'
import { addonCard } from './patchbay-addon-strip'

it('starts a cable from a request the Add-on puts to a model', () => {
  const quiz: PatchbayAddonPort = {
    runId: 'study', installationId: 'quiz', outputs: [], actions: [], inPorts: ['refresh'], outPorts: ['exact:grade', 'all'],
    outJacks: [{ jack: 'addon:study/quiz.out.exact:grade', produced: true }, { jack: 'addon:study/quiz.out.all', produced: false }],
  }
  expect(addonCard(quiz, null, [], new Set(), false).outPorts.map(port => port.jack)).toEqual(['addon:study/quiz.out.exact:grade'])
})
