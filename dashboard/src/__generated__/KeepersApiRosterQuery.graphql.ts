/**
 * @generated SignedSource<<bab396fb3f9ede4f260ed9356d9c1e42>>
 * @relayHash 519094db8ba3d7d78786cbe4cf6d6548
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 82c8a0b393c3305f08057d7985c4c04a05b09173bab1e2728383754a7284972f

import { ConcreteRequest } from 'relay-runtime';
export type KeeperAttentionState = "BLOCKED" | "CLEAR" | "RETRYING" | "%future added value";
export type KeeperContextProvenance = "ESTIMATED" | "MEASURED" | "UNAVAILABLE" | "%future added value";
export type KeeperOwnershipKind = "OPERATOR" | "PERSON" | "UNKNOWN" | "%future added value";
export type KeeperPathRestStatus = "RESTING" | "SERVING" | "%future added value";
export type KeeperPreparationRequirement = "DECLARATION_INVALID" | "RUNTIME_CHECK_REQUIRED" | "SANDBOX_CHECK_REQUIRED" | "%future added value";
export type KeepersApiRosterQuery$variables = {
  fresh?: boolean | null | undefined;
  name?: string | null | undefined;
  offset?: number | null | undefined;
};
export type KeepersApiRosterQuery$data = {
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
    readonly keepers: ReadonlyArray<{
      readonly __typename: "KeeperRosterDeclared";
      readonly attention: {
        readonly state: KeeperAttentionState;
        readonly summary: string | null | undefined;
      };
      readonly candleAccountRevision: string | null | undefined;
      readonly candleBalanceMilli: string | null | undefined;
      readonly group: string | null | undefined;
      readonly keepaliveRunning: boolean;
      readonly name: string;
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
      readonly name: string;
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
      readonly runtimeId: string;
      readonly runtimeLaneObservationJson: string | null | undefined;
      readonly runtimePathRest: {
        readonly releaseAt: number | null | undefined;
        readonly releaseBasis: string | null | undefined;
        readonly runtimeId: string;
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
      readonly name: string;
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
    }>;
    readonly limit: number;
    readonly nextOffset: number | null | undefined;
    readonly observerInstanceId: string;
    readonly offset: number | null | undefined;
    readonly rosterRevision: string | null | undefined;
    readonly total: number;
    readonly truncated: boolean;
  };
};
export type KeepersApiRosterQuery = {
  response: KeepersApiRosterQuery$data;
  variables: KeepersApiRosterQuery$variables;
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
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "status",
  "storageKey": null
},
v3 = [
  (v2/*:: as any*/)
],
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "name",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "group",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "concreteType": "KeeperOwnership",
  "kind": "LinkedField",
  "name": "ownership",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "kind",
      "storageKey": null
    },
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
v7 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "sandboxProfile",
    "storageKey": null
  }
],
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "phase",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keepaliveRunning",
  "storageKey": null
},
v10 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "runtimeId",
  "storageKey": null
},
v11 = {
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
v12 = {
  "alias": null,
  "args": null,
  "concreteType": null,
  "kind": "LinkedField",
  "name": "portrait",
  "plural": false,
  "selections": [
    (v1/*:: as any*/),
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
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "reason",
          "storageKey": null
        }
      ],
      "type": "KeeperPortraitUnavailable",
      "abstractKey": null
    }
  ],
  "storageKey": null
},
v13 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "candleBalanceMilli",
  "storageKey": null
},
v14 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "candleAccountRevision",
  "storageKey": null
},
v15 = [
  {
    "alias": null,
    "args": [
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
    "concreteType": "KeeperRosterPage",
    "kind": "LinkedField",
    "name": "keepers",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "observerInstanceId",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "total",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "limit",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "truncated",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "offset",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "nextOffset",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "rosterRevision",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "candle",
        "plural": false,
        "selections": [
          (v1/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": (v3/*:: as any*/),
            "type": "KeeperCandleReady",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v3/*:: as any*/),
            "type": "KeeperCandleOff",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v3/*:: as any*/),
            "type": "KeeperCandleDisabled",
            "abstractKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "keepers",
        "plural": true,
        "selections": [
          (v1/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              (v4/*:: as any*/),
              (v5/*:: as any*/),
              (v6/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": "KeeperBriefMeta",
                "kind": "LinkedField",
                "name": "meta",
                "plural": false,
                "selections": (v7/*:: as any*/),
                "storageKey": null
              },
              (v2/*:: as any*/),
              (v8/*:: as any*/),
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
              (v9/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "activationMode",
                "storageKey": null
              },
              (v10/*:: as any*/),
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
              (v11/*:: as any*/),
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
              {
                "alias": null,
                "args": null,
                "concreteType": "KeeperPathRest",
                "kind": "LinkedField",
                "name": "runtimePathRest",
                "plural": false,
                "selections": [
                  (v2/*:: as any*/),
                  (v10/*:: as any*/),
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
              (v12/*:: as any*/),
              (v13/*:: as any*/),
              (v14/*:: as any*/)
            ],
            "type": "KeeperRosterReady",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v4/*:: as any*/),
              (v5/*:: as any*/),
              (v6/*:: as any*/),
              (v2/*:: as any*/),
              (v8/*:: as any*/),
              (v9/*:: as any*/),
              (v11/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "preparationRequirements",
                "storageKey": null
              },
              (v12/*:: as any*/),
              (v13/*:: as any*/),
              (v14/*:: as any*/)
            ],
            "type": "KeeperRosterDeclared",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v4/*:: as any*/),
              (v5/*:: as any*/),
              (v6/*:: as any*/),
              (v9/*:: as any*/),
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
                "selections": (v7/*:: as any*/),
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "persistedActivationMode",
                "storageKey": null
              },
              (v12/*:: as any*/),
              (v13/*:: as any*/),
              (v14/*:: as any*/)
            ],
            "type": "KeeperRosterUnreadable",
            "abstractKey": null
          }
        ],
        "storageKey": null
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "KeepersApiRosterQuery",
    "selections": (v15/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "KeepersApiRosterQuery",
    "selections": (v15/*:: as any*/)
  },
  "params": {
    "id": "82c8a0b393c3305f08057d7985c4c04a05b09173bab1e2728383754a7284972f",
    "metadata": {},
    "name": "KeepersApiRosterQuery",
    "operationKind": "query",
    "text": null
  }
};
})();

(node as any).hash = "6d9e97f768ab30dda450e48eca3923aa";

export default node;
