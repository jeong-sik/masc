/**
 * @generated SignedSource<<353bcb0fbed46db772cdc5a5199faf21>>
 * @relayHash 16680816919390a37bd857c17c077b68
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 7da218fde12711a1eb32fd49f08782c7587c6812380f08f33bfc7bf75a2c00e2

import { ConcreteRequest } from 'relay-runtime';
export type KeeperAttentionState = "BLOCKED" | "CLEAR" | "RETRYING" | "%future added value";
export type KeeperContextProvenance = "ESTIMATED" | "MEASURED" | "UNAVAILABLE" | "%future added value";
export type KeeperOwnershipKind = "OPERATOR" | "PERSON" | "UNKNOWN" | "%future added value";
export type KeeperPathRestStatus = "NOT_LOADED" | "RESTING" | "SERVING" | "UNASSIGNED" | "%future added value";
export type KeeperPreparationRequirement = "DECLARATION_INVALID" | "RUNTIME_CHECK_REQUIRED" | "SANDBOX_CHECK_REQUIRED" | "%future added value";
export type KeeperReceiptDispositionKind = "EFFECT_REVIEW_REQUIRED" | "FAIL_OPEN_NEXT_RUNTIME" | "OPERATOR_ACTION_REQUIRED" | "PASS" | "PASS_NEXT_MODEL" | "RETRY_LATER" | "SKIPPED" | "UNKNOWN" | "USER_CANCELLED" | "%future added value";
export type KeeperReceiptDispositionReason = "ACCEPT_REJECTED" | "AUTHORIZATION_REFUSED" | "CANCELLED" | "CONFIG_INVALID" | "DEGRADED_RETRY" | "HEALTHY" | "INPUT_REQUIRED" | "INTERNAL_ERROR" | "OFFICIAL_CLIENT_SESSION_REFUSED" | "PHASE_SKIPPED" | "PROVIDER_ATTEMPT_EFFECT_FENCED" | "PROVIDER_RUNTIME_ERROR" | "RUNTIME_EXHAUSTED" | "RUNTIME_FALLBACK" | "TERMINAL_EFFECT_FAILED" | "TOOL_CORRECTION_LOST" | "TRANSCRIPT_CORRUPTION" | "TRANSIENT_RUNTIME_RETRY" | "UNMAPPED_RUNTIME_STATE" | "%future added value";
export type KeeperRosterRelayQuery$variables = {
  fresh?: boolean | null | undefined;
  name?: string | null | undefined;
  offset?: number | null | undefined;
};
export type KeeperRosterRelayQuery$data = {
  readonly keepers: {
    readonly candle: {
      readonly __typename: "KeeperCandleDisabled";
      readonly status: string;
    } | {
      readonly __typename: "KeeperCandleOff";
      readonly status: string;
    } | {
      readonly __typename: "KeeperCandleReady";
      readonly status: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    } | null | undefined;
    readonly limit: number;
    readonly members: ReadonlyArray<{
      readonly name: string;
      readonly observation: {
        readonly __typename: "KeeperRosterDeclared";
        readonly attention: {
          readonly state: KeeperAttentionState;
          readonly summary: string | null | undefined;
        };
        readonly bootRefusal: string | null | undefined;
        readonly candleAccountRevision: string | null | undefined;
        readonly candleBalanceMilli: string | null | undefined;
        readonly group: string | null | undefined;
        readonly keepaliveRunning: boolean;
        readonly ownership: {
          readonly kind: KeeperOwnershipKind;
          readonly ownerAccountId: string | null | undefined;
        };
        readonly phase: string;
        readonly portrait: {
          readonly __typename: "KeeperPortraitReady";
          readonly equipment: {
            readonly back: string;
            readonly base: string;
            readonly face: string;
            readonly hand: string;
            readonly head: string;
            readonly neck: string;
          };
        } | {
          readonly __typename: "KeeperPortraitUnavailable";
          readonly reason: string;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        };
        readonly preparationRequirements: ReadonlyArray<KeeperPreparationRequirement>;
        readonly status: string;
      } | {
        readonly __typename: "KeeperRosterReady";
        readonly activationMode: string;
        readonly attention: {
          readonly state: KeeperAttentionState;
          readonly summary: string | null | undefined;
        };
        readonly bootRefusal: string | null | undefined;
        readonly candleAccountRevision: string | null | undefined;
        readonly candleBalanceMilli: string | null | undefined;
        readonly context: {
          readonly contextMax: number | null | undefined;
          readonly contextRatio: number | null | undefined;
          readonly contextTokens: number | null | undefined;
          readonly estimatedContextRatio: number | null | undefined;
          readonly metricsUnavailableReason: string | null | undefined;
          readonly provenance: KeeperContextProvenance;
        };
        readonly failingSince: number | null | undefined;
        readonly group: string | null | undefined;
        readonly health: string;
        readonly keepaliveRunning: boolean;
        readonly lastFailure: {
          readonly atUnix: number | null | undefined;
          readonly cause: string;
        } | null | undefined;
        readonly meta: {
          readonly sandboxProfile: string;
        };
        readonly nextAction: string | null | undefined;
        readonly operatorDisposition: string | null | undefined;
        readonly operatorDispositionReason: string | null | undefined;
        readonly ownership: {
          readonly kind: KeeperOwnershipKind;
          readonly ownerAccountId: string | null | undefined;
        };
        readonly paused: boolean;
        readonly phase: string;
        readonly portrait: {
          readonly __typename: "KeeperPortraitReady";
          readonly equipment: {
            readonly back: string;
            readonly base: string;
            readonly face: string;
            readonly hand: string;
            readonly head: string;
            readonly neck: string;
          };
        } | {
          readonly __typename: "KeeperPortraitUnavailable";
          readonly reason: string;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        };
        readonly receiptDisposition: {
          readonly kind: KeeperReceiptDispositionKind;
          readonly reason: KeeperReceiptDispositionReason;
        } | null | undefined;
        readonly recentTurns: {
          readonly knownSince: number;
          readonly slots: ReadonlyArray<{
            readonly chat: number;
            readonly failed: number;
            readonly ok: number;
            readonly own: number;
            readonly reacted: number;
            readonly rested: number;
            readonly scheduled: number;
            readonly startsAt: number;
            readonly unknown: number;
          }>;
        } | null | undefined;
        readonly runtimeBlockerSignature: string | null | undefined;
        readonly runtimeBlockerSummary: string | null | undefined;
        readonly runtimeId: string | null | undefined;
        readonly runtimeLaneObservationJson: string | null | undefined;
        readonly runtimePathRest: {
          readonly releaseAt: number | null | undefined;
          readonly releaseBasis: string | null | undefined;
          readonly runtimeId: string | null | undefined;
          readonly status: KeeperPathRestStatus;
        };
        readonly status: string;
      } | {
        readonly __typename: "KeeperRosterUnreadable";
        readonly candleAccountRevision: string | null | undefined;
        readonly candleBalanceMilli: string | null | undefined;
        readonly effectiveMetaError: {
          readonly message: string;
        };
        readonly group: string | null | undefined;
        readonly keepaliveRunning: boolean;
        readonly ownership: {
          readonly kind: KeeperOwnershipKind;
          readonly ownerAccountId: string | null | undefined;
        };
        readonly persistedActivationMode: string | null | undefined;
        readonly persistedMeta: {
          readonly sandboxProfile: string;
        } | null | undefined;
        readonly portrait: {
          readonly __typename: "KeeperPortraitReady";
          readonly equipment: {
            readonly back: string;
            readonly base: string;
            readonly face: string;
            readonly hand: string;
            readonly head: string;
            readonly neck: string;
          };
        } | {
          readonly __typename: "KeeperPortraitUnavailable";
          readonly reason: string;
        } | {
          // This will never be '%other', but we need some
          // value in case none of the concrete values match.
          readonly __typename: "%other";
        };
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
    }>;
    readonly nextOffset: number | null | undefined;
    readonly observerInstanceId: string;
    readonly offset: number | null | undefined;
    readonly rosterRevision: string | null | undefined;
    readonly total: number;
    readonly truncated: boolean;
  };
};
export type KeeperRosterRelayQuery = {
  response: KeeperRosterRelayQuery$data;
  variables: KeeperRosterRelayQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "fresh"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "name"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "offset"
  }
],
v1 = [
  {
    "kind": "Variable",
    "name": "fresh",
    "variableName": "fresh"
  },
  {
    "kind": "Variable",
    "name": "name",
    "variableName": "name"
  },
  {
    "kind": "Variable",
    "name": "offset",
    "variableName": "offset"
  }
],
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "observerInstanceId",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "total",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "limit",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "truncated",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "offset",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "nextOffset",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "rosterRevision",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "status",
  "storageKey": null
},
v11 = [
  (v10/*:: as any*/)
],
v12 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "candle",
  "plural": false,
  "selections": [
    (v9/*:: as any*/),
    {
      "kind": "InlineFragment",
      "selections": (v11/*:: as any*/),
      "type": "KeeperCandleReady",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v11/*:: as any*/),
      "type": "KeeperCandleOff",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": (v11/*:: as any*/),
      "type": "KeeperCandleDisabled",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "name",
  "storageKey": null
},
v14 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "group",
  "storageKey": null
},
v15 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v16 = {
  "alias": null,
  "args": null,
  "concreteType": "KeeperOwnership",
  "kind": "LinkedField",
  "name": "ownership",
  "plural": false,
  "selections": [
    (v15/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "ownerAccountId",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v17 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "sandboxProfile",
    "storageKey": null
  }
],
v18 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "phase",
  "storageKey": null
},
v19 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keepaliveRunning",
  "storageKey": null
},
v20 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "runtimeId",
  "storageKey": null
},
v21 = {
  "alias": null,
  "args": null,
  "concreteType": "KeeperAttention",
  "kind": "LinkedField",
  "name": "attention",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "state",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "summary",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v22 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "bootRefusal",
  "storageKey": null
},
v23 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reason",
  "storageKey": null
},
v24 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "portrait",
  "plural": false,
  "selections": [
    (v9/*:: as any*/),
    {
      "kind": "InlineFragment",
      "selections": [
        {
          "alias": null,
          "args": null,
          "concreteType": "KeeperPortraitEquipment",
          "kind": "LinkedField",
          "name": "equipment",
          "plural": false,
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "face",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "neck",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "head",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "hand",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "base",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "back",
              "storageKey": null
            }
          ],
          "storageKey": null
        }
      ],
      "type": "KeeperPortraitReady",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        (v23/*:: as any*/)
      ],
      "type": "KeeperPortraitUnavailable",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v25 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "candleBalanceMilli",
  "storageKey": null
},
v26 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "candleAccountRevision",
  "storageKey": null
},
v27 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "observation",
  "plural": false,
  "selections": [
    (v9/*:: as any*/),
    {
      "kind": "InlineFragment",
      "selections": [
        (v14/*:: as any*/),
        (v16/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "concreteType": "KeeperBriefMeta",
          "kind": "LinkedField",
          "name": "meta",
          "plural": false,
          "selections": (v17/*:: as any*/),
          "storageKey": null
        },
        (v10/*:: as any*/),
        (v18/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "health",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "paused",
          "storageKey": null
        },
        (v19/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "activationMode",
          "storageKey": null
        },
        (v20/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "concreteType": "KeeperContextObservation",
          "kind": "LinkedField",
          "name": "context",
          "plural": false,
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "contextRatio",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "contextTokens",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "contextMax",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "provenance",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "estimatedContextRatio",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "metricsUnavailableReason",
              "storageKey": null
            }
          ],
          "storageKey": null
        },
        (v21/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "runtimeBlockerSummary",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "runtimeBlockerSignature",
          "storageKey": null
        },
        (v22/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "concreteType": "KeeperPathRest",
          "kind": "LinkedField",
          "name": "runtimePathRest",
          "plural": false,
          "selections": [
            (v10/*:: as any*/),
            (v20/*:: as any*/),
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "releaseAt",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "releaseBasis",
              "storageKey": null
            }
          ],
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "operatorDisposition",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "operatorDispositionReason",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "concreteType": "KeeperReceiptDisposition",
          "kind": "LinkedField",
          "name": "receiptDisposition",
          "plural": false,
          "selections": [
            (v15/*:: as any*/),
            (v23/*:: as any*/)
          ],
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "failingSince",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "nextAction",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "runtimeLaneObservationJson",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "concreteType": "KeeperLastFailure",
          "kind": "LinkedField",
          "name": "lastFailure",
          "plural": false,
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "cause",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "atUnix",
              "storageKey": null
            }
          ],
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "concreteType": "KeeperRecentTurns",
          "kind": "LinkedField",
          "name": "recentTurns",
          "plural": false,
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "knownSince",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "concreteType": "KeeperRecentTurnSlot",
              "kind": "LinkedField",
              "name": "slots",
              "plural": true,
              "selections": [
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "startsAt",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "ok",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "rested",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "failed",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "scheduled",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "reacted",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "chat",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "own",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "unknown",
                  "storageKey": null
                }
              ],
              "storageKey": null
            }
          ],
          "storageKey": null
        },
        (v24/*:: as any*/),
        (v25/*:: as any*/),
        (v26/*:: as any*/)
      ],
      "type": "KeeperRosterReady",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        (v14/*:: as any*/),
        (v16/*:: as any*/),
        (v10/*:: as any*/),
        (v18/*:: as any*/),
        (v19/*:: as any*/),
        (v21/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "preparationRequirements",
          "storageKey": null
        },
        (v22/*:: as any*/),
        (v24/*:: as any*/),
        (v25/*:: as any*/),
        (v26/*:: as any*/)
      ],
      "type": "KeeperRosterDeclared",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        (v14/*:: as any*/),
        (v16/*:: as any*/),
        (v19/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "concreteType": "KeeperEffectiveMetaError",
          "kind": "LinkedField",
          "name": "effectiveMetaError",
          "plural": false,
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "message",
              "storageKey": null
            }
          ],
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "concreteType": "KeeperBriefMeta",
          "kind": "LinkedField",
          "name": "persistedMeta",
          "plural": false,
          "selections": (v17/*:: as any*/),
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "persistedActivationMode",
          "storageKey": null
        },
        (v24/*:: as any*/),
        (v25/*:: as any*/),
        (v26/*:: as any*/)
      ],
      "type": "KeeperRosterUnreadable",
      "abstractKey": null
    }
  ],
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "KeeperRosterRelayQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": "KeeperRosterPage",
        "kind": "LinkedField",
        "name": "keepers",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          (v3/*:: as any*/),
          (v4/*:: as any*/),
          (v5/*:: as any*/),
          (v6/*:: as any*/),
          (v7/*:: as any*/),
          (v8/*:: as any*/),
          (v12/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "Keeper",
            "kind": "LinkedField",
            "name": "members",
            "plural": true,
            "selections": [
              (v13/*:: as any*/),
              (v27/*:: as any*/)
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "KeeperRosterRelayQuery",
    "selections": [
      {
        "alias": null,
        "args": (v1/*:: as any*/),
        "concreteType": "KeeperRosterPage",
        "kind": "LinkedField",
        "name": "keepers",
        "plural": false,
        "selections": [
          (v2/*:: as any*/),
          (v3/*:: as any*/),
          (v4/*:: as any*/),
          (v5/*:: as any*/),
          (v6/*:: as any*/),
          (v7/*:: as any*/),
          (v8/*:: as any*/),
          (v12/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "Keeper",
            "kind": "LinkedField",
            "name": "members",
            "plural": true,
            "selections": [
              (v13/*:: as any*/),
              (v27/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "id",
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "16680816919390a37bd857c17c077b68",
    "id": "7da218fde12711a1eb32fd49f08782c7587c6812380f08f33bfc7bf75a2c00e2",
    "metadata": {},
    "name": "KeeperRosterRelayQuery",
    "operationKind": "query",
    "text": "query KeeperRosterRelayQuery(\n  $fresh: Boolean\n  $name: String\n  $offset: Int\n) {\n  keepers(fresh: $fresh, name: $name, offset: $offset) {\n    observerInstanceId\n    total\n    limit\n    truncated\n    offset\n    nextOffset\n    rosterRevision\n    candle {\n      __typename\n      ... on KeeperCandleReady {\n        status\n      }\n      ... on KeeperCandleOff {\n        status\n      }\n      ... on KeeperCandleDisabled {\n        status\n      }\n    }\n    members {\n      name\n      observation {\n        __typename\n        ... on KeeperRosterReady {\n          group\n          ownership {\n            kind\n            ownerAccountId\n          }\n          meta {\n            sandboxProfile\n          }\n          status\n          phase\n          health\n          paused\n          keepaliveRunning\n          activationMode\n          runtimeId\n          context {\n            contextRatio\n            contextTokens\n            contextMax\n            provenance\n            estimatedContextRatio\n            metricsUnavailableReason\n          }\n          attention {\n            state\n            summary\n          }\n          runtimeBlockerSummary\n          runtimeBlockerSignature\n          bootRefusal\n          runtimePathRest {\n            status\n            runtimeId\n            releaseAt\n            releaseBasis\n          }\n          operatorDisposition\n          operatorDispositionReason\n          receiptDisposition {\n            kind\n            reason\n          }\n          failingSince\n          nextAction\n          runtimeLaneObservationJson\n          lastFailure {\n            cause\n            atUnix\n          }\n          recentTurns {\n            knownSince\n            slots {\n              startsAt\n              ok\n              rested\n              failed\n              scheduled\n              reacted\n              chat\n              own\n              unknown\n            }\n          }\n          portrait {\n            __typename\n            ... on KeeperPortraitReady {\n              equipment {\n                face\n                neck\n                head\n                hand\n                base\n                back\n              }\n            }\n            ... on KeeperPortraitUnavailable {\n              reason\n            }\n          }\n          candleBalanceMilli\n          candleAccountRevision\n        }\n        ... on KeeperRosterDeclared {\n          group\n          ownership {\n            kind\n            ownerAccountId\n          }\n          status\n          phase\n          keepaliveRunning\n          attention {\n            state\n            summary\n          }\n          preparationRequirements\n          bootRefusal\n          portrait {\n            __typename\n            ... on KeeperPortraitReady {\n              equipment {\n                face\n                neck\n                head\n                hand\n                base\n                back\n              }\n            }\n            ... on KeeperPortraitUnavailable {\n              reason\n            }\n          }\n          candleBalanceMilli\n          candleAccountRevision\n        }\n        ... on KeeperRosterUnreadable {\n          group\n          ownership {\n            kind\n            ownerAccountId\n          }\n          keepaliveRunning\n          effectiveMetaError {\n            message\n          }\n          persistedMeta {\n            sandboxProfile\n          }\n          persistedActivationMode\n          portrait {\n            __typename\n            ... on KeeperPortraitReady {\n              equipment {\n                face\n                neck\n                head\n                hand\n                base\n                back\n              }\n            }\n            ... on KeeperPortraitUnavailable {\n              reason\n            }\n          }\n          candleBalanceMilli\n          candleAccountRevision\n        }\n      }\n      id\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "d4636908aff0a1bafc1bf765a37f01de";

export default node;
