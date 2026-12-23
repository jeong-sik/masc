/** What the connect window asks of the server. */

import { modelsLine, rereadSettings, storedSettings } from '../models-read'
import { saveModelChanges } from '../save'
import { checkSteps } from './check-steps'
import { connectAccount } from './connect-account'
import type { FlowServer } from './connect-flow'
import { replaceKey } from './replace-key'
import { sayTo, signIn } from './sign-in'

export const connectServer: FlowServer = {
  // Without settings the row says that nothing was asked.
  stored: () => storedSettings().catch(() => null),
  reread: () => rereadSettings(),
  line: modelsLine,
  save: saveModelChanges,
  connect: connectAccount,
  replaceKey,
  say: sayTo,
  check: checkSteps,
  signIn,
}
