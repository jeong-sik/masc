import { parseGraphqlRequest } from './graphql-request'

export const TURN_RECORD_GQL_OP = 'KeeperTurnRecordRelayQuery'
export const TURN_TRANSCRIPT_GQL_OP = 'KeeperTurnTranscriptRelayQuery'
export const PROVIDER_INPUT_MANIFEST_GQL_OP = 'KeeperProviderInputManifestRelayQuery'
export const PROVIDER_INPUT_PART_GQL_OP = 'KeeperProviderInputPartRelayQuery'

export function parseTurnRecordGql(
  input: RequestInfo | URL,
  init?: RequestInit,
): { readonly keeper: string; readonly turnRef: string } | null {
  const req = parseGraphqlRequest(input, init)
  if (req?.op !== TURN_RECORD_GQL_OP) return null
  return {
    keeper: typeof req.vars.keeper === 'string' ? req.vars.keeper : '',
    turnRef: typeof req.vars.turnRef === 'string' ? req.vars.turnRef : '',
  }
}

export function parseTurnTranscriptGql(
  input: RequestInfo | URL,
  init?: RequestInit,
): { readonly keeper: string; readonly turnRef: string } | null {
  const req = parseGraphqlRequest(input, init)
  if (req?.op !== TURN_TRANSCRIPT_GQL_OP) return null
  return {
    keeper: typeof req.vars.keeper === 'string' ? req.vars.keeper : '',
    turnRef: typeof req.vars.turnRef === 'string' ? req.vars.turnRef : '',
  }
}

export function parseProviderInputManifestGql(
  input: RequestInfo | URL,
  init?: RequestInit,
): {
  readonly keeper: string
  readonly turnRef: string
  readonly includeReplyEvidence: boolean | undefined
} | null {
  const req = parseGraphqlRequest(input, init)
  if (req?.op !== PROVIDER_INPUT_MANIFEST_GQL_OP) return null
  return {
    keeper: typeof req.vars.keeper === 'string' ? req.vars.keeper : '',
    turnRef: typeof req.vars.turnRef === 'string' ? req.vars.turnRef : '',
    includeReplyEvidence:
      typeof req.vars.includeReplyEvidence === 'boolean'
        ? req.vars.includeReplyEvidence
        : undefined,
  }
}

export function parseProviderInputPartGql(
  input: RequestInfo | URL,
  init?: RequestInit,
): {
  readonly keeper: string
  readonly turnRef: string
  readonly index: number
  readonly includeReplyEvidence: boolean | undefined
} | null {
  const req = parseGraphqlRequest(input, init)
  if (req?.op !== PROVIDER_INPUT_PART_GQL_OP) return null
  return {
    keeper: typeof req.vars.keeper === 'string' ? req.vars.keeper : '',
    turnRef: typeof req.vars.turnRef === 'string' ? req.vars.turnRef : '',
    index: typeof req.vars.index === 'number' ? req.vars.index : -1,
    includeReplyEvidence:
      typeof req.vars.includeReplyEvidence === 'boolean'
        ? req.vars.includeReplyEvidence
        : undefined,
  }
}

function stripDashboardSurface(raw: Record<string, unknown>): Record<string, unknown> {
  if (!Object.hasOwn(raw, 'dashboard_surface')) return raw
  const { dashboard_surface: _ignored, ...rest } = raw
  void _ignored
  return rest
}

export function turnRecordRelayData(
  keeper: string,
  turnRef: string,
  record: Record<string, unknown>,
  skippedRows = 0,
): { readonly data: unknown } {
  return {
    data: {
      keeperTurnDiagnostics: {
        keeper,
        turnRef,
        turnRecord: {
          __typename: 'KeeperTurnRecordDiagnosticReady',
          skippedRows,
          recordJson: JSON.stringify(record),
        },
      },
    },
  }
}

export function turnRecordRelayNotFound(
  keeper: string,
  turnRef: string,
  detail = 'No turn record with this Turn_ref exists for this Keeper',
): { readonly data: unknown } {
  return {
    data: {
      keeperTurnDiagnostics: {
        keeper,
        turnRef,
        turnRecord: {
          __typename: 'KeeperTurnRecordNotFound',
          notFoundDetail: detail,
        },
      },
    },
  }
}

export function turnRecordRelayUnavailable(
  keeper: string,
  turnRef: string,
  detail = 'turn record store unavailable',
): { readonly data: unknown } {
  return {
    data: {
      keeperTurnDiagnostics: {
        keeper,
        turnRef,
        turnRecord: {
          __typename: 'KeeperTurnRecordUnavailable',
          unavailableDetail: detail,
        },
      },
    },
  }
}

function mapRoleToGraphql(role: unknown): unknown {
  if (typeof role !== 'string') return role
  const upper = role.toUpperCase()
  if (upper === 'USER' || upper === 'ASSISTANT' || upper === 'REQUEST_FAILURE') return upper
  return role
}

export function turnTranscriptRelayData(
  keeper: string,
  turnRef: string,
  payload: {
    readonly found: boolean
    readonly user: ReadonlyArray<{ readonly role: unknown; readonly content: unknown; readonly ts: unknown }>
    readonly assistant: ReadonlyArray<{ readonly role: unknown; readonly content: unknown; readonly ts: unknown }>
  },
): { readonly data: unknown } {
  return {
    data: {
      keeperTurnDiagnostics: {
        keeper,
        turnRef,
        turnTranscript: {
          __typename: 'KeeperTurnTranscriptReady',
          found: payload.found,
          user: payload.user.map((line) => ({
            role: mapRoleToGraphql(line.role),
            content: line.content,
            ts: line.ts,
          })),
          assistant: payload.assistant.map((line) => ({
            role: mapRoleToGraphql(line.role),
            content: line.content,
            ts: line.ts,
          })),
        },
      },
    },
  }
}

export function turnTranscriptRelayUnavailable(
  keeper: string,
  turnRef: string,
  detail = 'turn transcript unavailable',
): { readonly data: unknown } {
  return {
    data: {
      keeperTurnDiagnostics: {
        keeper,
        turnRef,
        turnTranscript: {
          __typename: 'KeeperTurnTranscriptUnavailable',
          detail,
        },
      },
    },
  }
}

export function providerInputManifestRelayData(
  keeper: string,
  turnRef: string,
  manifest: Record<string, unknown>,
): { readonly data: unknown } {
  return {
    data: {
      keeperTurnDiagnostics: {
        keeper,
        turnRef,
        providerInputManifest: {
          __typename: 'KeeperProviderInputManifestReady',
          manifestJson: JSON.stringify(stripDashboardSurface(manifest)),
        },
      },
    },
  }
}

export function providerInputManifestRelayNotFound(
  keeper: string,
  turnRef: string,
  detail = 'provider input snapshot not found',
): { readonly data: unknown } {
  return {
    data: {
      keeperTurnDiagnostics: {
        keeper,
        turnRef,
        providerInputManifest: {
          __typename: 'KeeperProviderInputManifestNotFound',
          notFoundDetail: detail,
        },
      },
    },
  }
}

export function providerInputManifestRelayUnavailable(
  keeper: string,
  turnRef: string,
  detail = 'provider input store unavailable',
): { readonly data: unknown } {
  return {
    data: {
      keeperTurnDiagnostics: {
        keeper,
        turnRef,
        providerInputManifest: {
          __typename: 'KeeperProviderInputManifestUnavailable',
          unavailableDetail: detail,
        },
      },
    },
  }
}

export function providerInputPartRelayData(
  keeper: string,
  turnRef: string,
  content: Record<string, unknown>,
): { readonly data: unknown } {
  return {
    data: {
      keeperTurnDiagnostics: {
        keeper,
        turnRef,
        providerInputPart: {
          __typename: 'KeeperProviderInputPartReady',
          partJson: JSON.stringify(stripDashboardSurface(content)),
        },
      },
    },
  }
}

export function providerInputPartRelayInvalidIndex(
  keeper: string,
  turnRef: string,
  detail = 'invalid index',
): { readonly data: unknown } {
  return {
    data: {
      keeperTurnDiagnostics: {
        keeper,
        turnRef,
        providerInputPart: {
          __typename: 'KeeperProviderInputPartInvalidIndex',
          invalidDetail: detail,
        },
      },
    },
  }
}

export function providerInputPartRelayNotFound(
  keeper: string,
  turnRef: string,
  detail = 'provider input part not found',
): { readonly data: unknown } {
  return {
    data: {
      keeperTurnDiagnostics: {
        keeper,
        turnRef,
        providerInputPart: {
          __typename: 'KeeperProviderInputPartNotFound',
          notFoundDetail: detail,
        },
      },
    },
  }
}

export function providerInputPartRelayUnavailable(
  keeper: string,
  turnRef: string,
  detail = 'provider input part unavailable',
): { readonly data: unknown } {
  return {
    data: {
      keeperTurnDiagnostics: {
        keeper,
        turnRef,
        providerInputPart: {
          __typename: 'KeeperProviderInputPartUnavailable',
          unavailableDetail: detail,
        },
      },
    },
  }
}
