/** Whether nobody knows if the server did what it was asked. */

import type { ApiError } from '../../../core/transport'
import { isRecord } from '../../../lib/type-guards'

/** Something on the way, such as a proxy, answers for a server that is gone, but gives no reason of ours. */
export const isUnheard = ({ kind, body }: ApiError): boolean =>
  kind === 'network' || kind === 'timeout' || kind === 'decode' || (kind === 'server' && !isRecord(body))
