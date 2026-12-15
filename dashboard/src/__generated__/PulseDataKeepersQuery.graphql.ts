/**
 * @generated SignedSource<<a040b3234272373923e66d0c44fa99ba>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type KeeperAttentionState = "BLOCKED" | "CLEAR" | "RETRYING" | "%future added value";
export type KeeperContextProvenance = "ESTIMATED" | "MEASURED" | "UNAVAILABLE" | "%future added value";
export type KeeperPathRestStatus = "RESTING" | "SERVING" | "%future added value";
export type PulseDataKeepersQuery$variables = {
  fresh?: boolean | null | undefined;
};
export type PulseDataKeepersQuery$data = {
  readonly keepers: {
    readonly keepers: ReadonlyArray<{
      readonly __typename: "KeeperRosterDeclared";
      readonly attention: {
        readonly state: KeeperAttentionState;
        readonly summary: string | null | undefined;
      };
      readonly candleBalanceMilli: string | null | undefined;
      readonly keepaliveRunning: boolean;
      readonly name: string;
      readonly phase: string;
      readonly status: string;
    } | {
      readonly __typename: "KeeperRosterReady";
      readonly attention: {
        readonly state: KeeperAttentionState;
        readonly summary: string | null | undefined;
      };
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
      readonly paused: boolean;
      readonly phase: string;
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
      readonly turnFailureStreak: {
        readonly count: number;
        readonly since: number | null | undefined;
      } | null | undefined;
    } | {
      readonly __typename: "KeeperRosterUnreadable";
      readonly candleBalanceMilli: string | null | undefined;
      readonly effectiveMetaError: {
        readonly message: string;
      };
      readonly keepaliveRunning: boolean;
      readonly name: string;
      readonly persistedMeta: {
        readonly sandboxProfile: string;
      } | null | undefined;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    }>;
  };
};
export type PulseDataKeepersQuery = {
  response: PulseDataKeepersQuery$data;
  variables: PulseDataKeepersQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "fresh"
  }
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "name",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "status",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "phase",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keepaliveRunning",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "runtimeId",
  "storageKey": null
},
v6 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "sandboxProfile",
    "storageKey": null
  }
],
v7 = {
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
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "candleBalanceMilli",
  "storageKey": null
},
v9 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "fresh",
        "variableName": "fresh"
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
        "concreteType": null,
        "kind": "LinkedField",
        "name": "keepers",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "__typename",
            "storageKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v1/*:: as any*/),
              (v2/*:: as any*/),
              (v3/*:: as any*/),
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
              (v4/*:: as any*/),
              (v5/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "concreteType": "KeeperBriefMeta",
                "kind": "LinkedField",
                "name": "meta",
                "plural": false,
                "selections": (v6/*:: as any*/),
                "storageKey": null
              },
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
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "nextAction",
                "storageKey": null
              },
              (v7/*:: as any*/),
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
                  (v5/*:: as any*/),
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
                "concreteType": "KeeperTurnFailureStreak",
                "kind": "LinkedField",
                "name": "turnFailureStreak",
                "plural": false,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "count",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "since",
                    "storageKey": null
                  }
                ],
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
              (v8/*:: as any*/)
            ],
            "type": "KeeperRosterReady",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v1/*:: as any*/),
              (v2/*:: as any*/),
              (v3/*:: as any*/),
              (v4/*:: as any*/),
              (v7/*:: as any*/),
              (v8/*:: as any*/)
            ],
            "type": "KeeperRosterDeclared",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v1/*:: as any*/),
              (v4/*:: as any*/),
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
                "selections": (v6/*:: as any*/),
                "storageKey": null
              },
              (v8/*:: as any*/)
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
    "name": "PulseDataKeepersQuery",
    "selections": (v9/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "PulseDataKeepersQuery",
    "selections": (v9/*:: as any*/)
  },
  "params": {
    "cacheID": "51666a7d7458298bf3776b2b9de26496",
    "id": null,
    "metadata": {},
    "name": "PulseDataKeepersQuery",
    "operationKind": "query",
    "text": "query PulseDataKeepersQuery(\n  $fresh: Boolean\n) {\n  keepers(fresh: $fresh) {\n    keepers {\n      __typename\n      ... on KeeperRosterReady {\n        name\n        status\n        phase\n        health\n        paused\n        keepaliveRunning\n        runtimeId\n        meta {\n          sandboxProfile\n        }\n        context {\n          contextRatio\n          contextTokens\n          contextMax\n          provenance\n          estimatedContextRatio\n          metricsUnavailableReason\n        }\n        nextAction\n        attention {\n          state\n          summary\n        }\n        runtimeBlockerSummary\n        runtimeBlockerSignature\n        runtimePathRest {\n          status\n          runtimeId\n          releaseAt\n          releaseBasis\n        }\n        operatorDisposition\n        operatorDispositionReason\n        failingSince\n        turnFailureStreak {\n          count\n          since\n        }\n        runtimeLaneObservationJson\n        lastFailure {\n          cause\n          atUnix\n        }\n        recentTurns {\n          knownSince\n          slots {\n            startsAt\n            ok\n            rested\n            failed\n            scheduled\n            reacted\n            chat\n            own\n            unknown\n          }\n        }\n        candleBalanceMilli\n      }\n      ... on KeeperRosterDeclared {\n        name\n        status\n        phase\n        keepaliveRunning\n        attention {\n          state\n          summary\n        }\n        candleBalanceMilli\n      }\n      ... on KeeperRosterUnreadable {\n        name\n        keepaliveRunning\n        effectiveMetaError {\n          message\n        }\n        persistedMeta {\n          sandboxProfile\n        }\n        candleBalanceMilli\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "68aff4bd15e39b223ab64519d0e73326";

export default node;
