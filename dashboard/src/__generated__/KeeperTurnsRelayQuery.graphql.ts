/**
 * @generated SignedSource<<36622f49c09a64805c91b2012984cd53>>
 * @relayHash d055eb68903ece5a2b55d468ef530697
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 8cb3b7f8e22decbc300d9741ba22b1b70f3e20f3a96bb6cb7a903d2c6ed19316

import { ConcreteRequest } from 'relay-runtime';
export type KeeperTurnActivity = "AWAITING_RESPONSE" | "FAILED" | "PREPARING" | "RECEIVING_RESPONSE" | "TOOL_OBSERVED" | "%future added value";
export type KeeperTurnLane = "AUTONOMOUS" | "CHAT_OPERATION" | "MAINTENANCE" | "%future added value";
export type KeeperTurnPreparationPhase = "ADDON_START_WAIT" | "CONTEXT" | "LANE_INPUTS" | "PROMPT" | "SKILLS" | "TASK" | "TOOLS" | "WIKI" | "WORKSPACE_MEMORY" | "WORLD" | "%future added value";
export type KeeperTurnPreparationState = "ACTIVE" | "CANCELLED" | "PREPARED" | "RAISED" | "REJECTED" | "%future added value";
export type KeeperTurnResponseChannel = "NO_CONTENT" | "PREFILL" | "TEXT" | "THINKING" | "%future added value";
export type KeeperTurnToolStage = "EXECUTING" | "REQUESTED" | "%future added value";
export type KeeperTurnWaitingState = "BUSY" | "DEFERRED" | "IDLE" | "WAITING" | "%future added value";
export type KeeperTurnsRelayQuery$variables = Record<PropertyKey, never>;
export type KeeperTurnsRelayQuery$data = {
  readonly keeperTurns: {
    readonly keepers: ReadonlyArray<{
      readonly __typename: "KeeperTurnReady";
      readonly chatControlToken: string;
      readonly keeperName: string;
      readonly turn: {
        readonly interruptToken: string;
        readonly lane: KeeperTurnLane;
        readonly ownerKey: string;
        readonly preview: {
          readonly activity: KeeperTurnActivity;
          readonly lastFailure: string | null | undefined;
          readonly lastTool: string | null | undefined;
          readonly openActivities: ReadonlyArray<{
            readonly __typename: "KeeperTurnOpenResponse";
            readonly channel: KeeperTurnResponseChannel;
            readonly prefill: {
              readonly processedTokens: number;
              readonly totalTokens: number;
            } | null | undefined;
            readonly sinceUnix: number;
            readonly startedAtUnix: number;
          } | {
            readonly __typename: "KeeperTurnOpenTool";
            readonly cohort: {
              readonly batchIndex: number;
              readonly batchSize: number;
              readonly concurrent: boolean;
            } | null | undefined;
            readonly name: string;
            readonly reach: string | null | undefined;
            readonly sinceUnix: number;
            readonly stage: KeeperTurnToolStage;
            readonly startedAtUnix: number;
            readonly toolUseId: string | null | undefined;
          } | {
            // This will never be '%other', but we need some
            // value in case none of the concrete values match.
            readonly __typename: "%other";
          }>;
          readonly preparation: {
            readonly phase: KeeperTurnPreparationPhase;
            readonly startedAtUnix: number;
            readonly state: KeeperTurnPreparationState;
          } | null | undefined;
          readonly revision: number;
          readonly runtimeId: string | null | undefined;
          readonly statusText: string;
          readonly textTail: string;
          readonly updatedAtUnix: number;
          readonly workContext: {
            readonly startReasons: ReadonlyArray<string>;
            readonly taskId: string | null | undefined;
          } | null | undefined;
        } | null | undefined;
        readonly previewObservedThrough: number;
        readonly startedAtUnix: number;
        readonly turnRef: string | null | undefined;
      } | null | undefined;
      readonly waiting: {
        readonly dueAt: number | null | undefined;
        readonly sources: ReadonlyArray<{
          readonly count: number;
          readonly source: string;
        }>;
        readonly state: KeeperTurnWaitingState;
        readonly stateHoldingCount: number;
        readonly waitingCount: number;
        readonly waitingHeads: ReadonlyArray<{
          readonly dueAt: number | null | undefined;
          readonly nextAction: string;
          readonly source: string;
          readonly what: string;
        }>;
      } | null | undefined;
    } | {
      readonly __typename: "KeeperTurnUnavailable";
      readonly detail: string;
      readonly keeperName: string;
      readonly waiting: {
        readonly dueAt: number | null | undefined;
        readonly sources: ReadonlyArray<{
          readonly count: number;
          readonly source: string;
        }>;
        readonly state: KeeperTurnWaitingState;
        readonly stateHoldingCount: number;
        readonly waitingCount: number;
        readonly waitingHeads: ReadonlyArray<{
          readonly dueAt: number | null | undefined;
          readonly nextAction: string;
          readonly source: string;
          readonly what: string;
        }>;
      } | null | undefined;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    }>;
    readonly observerInstanceId: string;
    readonly waitingErrors: ReadonlyArray<{
      readonly nextAction: string;
      readonly source: string;
      readonly waitingOn: string;
      readonly wakeProducer: string;
      readonly what: string;
    }>;
  };
};
export type KeeperTurnsRelayQuery = {
  response: KeeperTurnsRelayQuery$data;
  variables: KeeperTurnsRelayQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "source",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "what",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "nextAction",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keeperName",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "startedAtUnix",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "sinceUnix",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "state",
  "storageKey": null
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "dueAt",
  "storageKey": null
},
v9 = {
  "alias": null,
  "args": null,
  "concreteType": "KeeperTurnWaiting",
  "kind": "LinkedField",
  "name": "waiting",
  "plural": false,
  "selections": [
    (v7/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "waitingCount",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "stateHoldingCount",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "KeeperTurnWaitingSourceCount",
      "kind": "LinkedField",
      "name": "sources",
      "plural": true,
      "selections": [
        (v0/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "count",
          "storageKey": null
        }
      ],
      "storageKey": null
    },
    (v8/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "concreteType": "KeeperTurnWaitingHead",
      "kind": "LinkedField",
      "name": "waitingHeads",
      "plural": true,
      "selections": [
        (v0/*:: as any*/),
        (v1/*:: as any*/),
        (v8/*:: as any*/),
        (v2/*:: as any*/)
      ],
      "storageKey": null
    }
  ],
  "storageKey": null
},
v10 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "KeeperTurnsSnapshot",
    "kind": "LinkedField",
    "name": "keeperTurns",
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
        "concreteType": "KeeperTurnWaitingError",
        "kind": "LinkedField",
        "name": "waitingErrors",
        "plural": true,
        "selections": [
          (v0/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "waitingOn",
            "storageKey": null
          },
          (v1/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "wakeProducer",
            "storageKey": null
          },
          (v2/*:: as any*/)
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
          (v3/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              (v4/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "chatControlToken",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "KeeperActiveTurn",
                "kind": "LinkedField",
                "name": "turn",
                "plural": false,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "lane",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "turnRef",
                    "storageKey": null
                  },
                  (v5/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "interruptToken",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "ownerKey",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "previewObservedThrough",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "KeeperTurnPreview",
                    "kind": "LinkedField",
                    "name": "preview",
                    "plural": false,
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "statusText",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "runtimeId",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "activity",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "concreteType": null,
                        "kind": "LinkedField",
                        "name": "openActivities",
                        "plural": true,
                        "selections": [
                          (v3/*:: as any*/),
                          {
                            "kind": "InlineFragment",
                            "selections": [
                              {
                                "alias": null,
                                "args": null,
                                "kind": "ScalarField",
                                "name": "channel",
                                "storageKey": null
                              },
                              {
                                "alias": null,
                                "args": null,
                                "concreteType": "KeeperTurnPrefillProgress",
                                "kind": "LinkedField",
                                "name": "prefill",
                                "plural": false,
                                "selections": [
                                  {
                                    "alias": null,
                                    "args": null,
                                    "kind": "ScalarField",
                                    "name": "processedTokens",
                                    "storageKey": null
                                  },
                                  {
                                    "alias": null,
                                    "args": null,
                                    "kind": "ScalarField",
                                    "name": "totalTokens",
                                    "storageKey": null
                                  }
                                ],
                                "storageKey": null
                              },
                              (v5/*:: as any*/),
                              (v6/*:: as any*/)
                            ],
                            "type": "KeeperTurnOpenResponse",
                            "abstractKey": null
                          },
                          {
                            "kind": "InlineFragment",
                            "selections": [
                              {
                                "alias": null,
                                "args": null,
                                "kind": "ScalarField",
                                "name": "toolUseId",
                                "storageKey": null
                              },
                              {
                                "alias": null,
                                "args": null,
                                "kind": "ScalarField",
                                "name": "name",
                                "storageKey": null
                              },
                              {
                                "alias": null,
                                "args": null,
                                "kind": "ScalarField",
                                "name": "stage",
                                "storageKey": null
                              },
                              (v5/*:: as any*/),
                              (v6/*:: as any*/),
                              {
                                "alias": null,
                                "args": null,
                                "concreteType": "KeeperTurnToolCohort",
                                "kind": "LinkedField",
                                "name": "cohort",
                                "plural": false,
                                "selections": [
                                  {
                                    "alias": null,
                                    "args": null,
                                    "kind": "ScalarField",
                                    "name": "batchIndex",
                                    "storageKey": null
                                  },
                                  {
                                    "alias": null,
                                    "args": null,
                                    "kind": "ScalarField",
                                    "name": "batchSize",
                                    "storageKey": null
                                  },
                                  {
                                    "alias": null,
                                    "args": null,
                                    "kind": "ScalarField",
                                    "name": "concurrent",
                                    "storageKey": null
                                  }
                                ],
                                "storageKey": null
                              },
                              {
                                "alias": null,
                                "args": null,
                                "kind": "ScalarField",
                                "name": "reach",
                                "storageKey": null
                              }
                            ],
                            "type": "KeeperTurnOpenTool",
                            "abstractKey": null
                          }
                        ],
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "textTail",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "lastTool",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "lastFailure",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "updatedAtUnix",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "revision",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": [
                          {
                            "kind": "Literal",
                            "name": "includeAddonStartWait",
                            "value": true
                          }
                        ],
                        "concreteType": "KeeperTurnPreparation",
                        "kind": "LinkedField",
                        "name": "preparation",
                        "plural": false,
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "phase",
                            "storageKey": null
                          },
                          (v5/*:: as any*/),
                          (v7/*:: as any*/)
                        ],
                        "storageKey": "preparation(includeAddonStartWait:true)"
                      },
                      {
                        "alias": null,
                        "args": null,
                        "concreteType": "KeeperTurnWorkContext",
                        "kind": "LinkedField",
                        "name": "workContext",
                        "plural": false,
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "taskId",
                            "storageKey": null
                          },
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "startReasons",
                            "storageKey": null
                          }
                        ],
                        "storageKey": null
                      }
                    ],
                    "storageKey": null
                  }
                ],
                "storageKey": null
              },
              (v9/*:: as any*/)
            ],
            "type": "KeeperTurnReady",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v4/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "detail",
                "storageKey": null
              },
              (v9/*:: as any*/)
            ],
            "type": "KeeperTurnUnavailable",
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
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "KeeperTurnsRelayQuery",
    "selections": (v10/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "KeeperTurnsRelayQuery",
    "selections": (v10/*:: as any*/)
  },
  "params": {
    "cacheID": "d055eb68903ece5a2b55d468ef530697",
    "id": "8cb3b7f8e22decbc300d9741ba22b1b70f3e20f3a96bb6cb7a903d2c6ed19316",
    "metadata": {},
    "name": "KeeperTurnsRelayQuery",
    "operationKind": "query",
    "text": "query KeeperTurnsRelayQuery {\n  keeperTurns {\n    observerInstanceId\n    waitingErrors {\n      source\n      waitingOn\n      what\n      wakeProducer\n      nextAction\n    }\n    keepers {\n      __typename\n      ... on KeeperTurnReady {\n        keeperName\n        chatControlToken\n        turn {\n          lane\n          turnRef\n          startedAtUnix\n          interruptToken\n          ownerKey\n          previewObservedThrough\n          preview {\n            statusText\n            runtimeId\n            activity\n            openActivities {\n              __typename\n              ... on KeeperTurnOpenResponse {\n                channel\n                prefill {\n                  processedTokens\n                  totalTokens\n                }\n                startedAtUnix\n                sinceUnix\n              }\n              ... on KeeperTurnOpenTool {\n                toolUseId\n                name\n                stage\n                startedAtUnix\n                sinceUnix\n                cohort {\n                  batchIndex\n                  batchSize\n                  concurrent\n                }\n                reach\n              }\n            }\n            textTail\n            lastTool\n            lastFailure\n            updatedAtUnix\n            revision\n            preparation(includeAddonStartWait: true) {\n              phase\n              startedAtUnix\n              state\n            }\n            workContext {\n              taskId\n              startReasons\n            }\n          }\n        }\n        waiting {\n          state\n          waitingCount\n          stateHoldingCount\n          sources {\n            source\n            count\n          }\n          dueAt\n          waitingHeads {\n            source\n            what\n            dueAt\n            nextAction\n          }\n        }\n      }\n      ... on KeeperTurnUnavailable {\n        keeperName\n        detail\n        waiting {\n          state\n          waitingCount\n          stateHoldingCount\n          sources {\n            source\n            count\n          }\n          dueAt\n          waitingHeads {\n            source\n            what\n            dueAt\n            nextAction\n          }\n        }\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "327a18c4083d60a643efad91216b9112";

export default node;
