/**
 * @generated SignedSource<<b40587c10bbac66e86f9836549cb0894>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type PatchbayLaneArchetype = "GOAL" | "PIPELINE" | "SOLO" | "WATCH" | "%future added value";
export type PatchbayModuleKind = "ADDON" | "ARTIFACTS" | "BOARD" | "CANDLE" | "CONNECTOR" | "FUSION" | "GOAL" | "GROUP" | "KEEPER" | "SCHEDULE" | "TASKS" | "TOOL" | "UTILITY" | "VERIFIER" | "%future added value";
export type PatchbayOutPort = "ADDON_ACTION_COMPLETED" | "ADDON_OUTPUT" | "ALL" | "ARTIFACT_PUBLISHED" | "BOARD_COMMENT_PUBLISHED" | "BOARD_POST_PUBLISHED" | "BOARD_UPVOTED" | "CANDLE_PAYOUT_RECORDED" | "CONNECTOR_MENTION_RECEIVED" | "CONNECTOR_MESSAGE_RECEIVED" | "FUSION_DEGRADED" | "FUSION_SETTLED" | "GOAL_AWAITING_CONFIRMATION" | "GOAL_BLOCKED" | "GOAL_COMPLETED" | "GOAL_CRITERION_REVIEWED" | "GOAL_DROPPED" | "GOAL_EXECUTING" | "GOAL_PAUSED" | "GOAL_PHASE_CHANGED" | "GOAL_VERIFYING" | "GROUP_ALL_IDLE" | "SCHEDULE_COMPLETED" | "SCHEDULE_FAILED" | "SCHEDULE_TICK" | "STALLED" | "SWITCH_BRANCH" | "TASK_CANCELLED" | "TASK_CLAIMED" | "TASK_CREATED" | "TASK_DONE" | "TASK_STARTED" | "TASK_SUBMITTED" | "TOOL_CALLED" | "TOOL_FAILED" | "TOOL_SUCCEEDED" | "TURN_CLOSED" | "UTILITY_FIRE" | "VERDICT_APPROVED" | "VERDICT_REJECTED" | "%future added value";
export type PatchbayWakeMode = "AT_TICK" | "CARRY" | "NOW" | "%future added value";
export type LanesPatchLinksQuery$variables = Record<PropertyKey, never>;
export type LanesPatchLinksQuery$data = {
  readonly patchbay: {
    readonly aiCoverAvailable: boolean;
    readonly patches: ReadonlyArray<{
      readonly archetype: PatchbayLaneArchetype | null | undefined;
      readonly cables: ReadonlyArray<{
        readonly excludeActor: boolean;
        readonly from: {
          readonly module: {
            readonly installationId: string | null | undefined;
            readonly kind: PatchbayModuleKind;
            readonly name: string | null | undefined;
            readonly runId: string | null | undefined;
          };
          readonly port: PatchbayOutPort;
        };
        readonly fromJack: string;
        readonly fromJackProduced: boolean;
        readonly gate: string | null | undefined;
        readonly id: string;
        readonly lastFiredAt: number | null | undefined;
        readonly lastSubjectKey: string | null | undefined;
        readonly to: {
          readonly module: {
            readonly installationId: string | null | undefined;
            readonly kind: PatchbayModuleKind;
            readonly name: string | null | undefined;
            readonly runId: string | null | undefined;
          };
        };
        readonly toJack: string;
        readonly wake: PatchbayWakeMode;
        readonly whenFilter: string;
      }>;
      readonly enabled: boolean;
      readonly id: string;
      readonly mounted: ReadonlyArray<string>;
      readonly name: string;
    }>;
    readonly refusedPatches: ReadonlyArray<{
      readonly idOrFile: string;
      readonly reason: string;
    }>;
    readonly state: {
      readonly __typename: "PatchbayStateAbsent";
      readonly absent: boolean;
    } | {
      readonly __typename: "PatchbayStateLoaded";
      readonly loaded: boolean;
    } | {
      readonly __typename: "PatchbayStateMalformed";
      readonly detail: string;
    } | {
      readonly __typename: "PatchbayStateUnreadable";
      readonly detail: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
  };
};
export type LanesPatchLinksQuery = {
  response: LanesPatchLinksQuery$data;
  variables: LanesPatchLinksQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "id",
  "storageKey": null
},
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
  "concreteType": "PatchbayModuleAddr",
  "kind": "LinkedField",
  "name": "module",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "kind",
      "storageKey": null
    },
    (v1/*:: as any*/),
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "runId",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "installationId",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v3 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "detail",
    "storageKey": null
  }
],
v4 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "PatchbaySnapshot",
    "kind": "LinkedField",
    "name": "patchbay",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "aiCoverAvailable",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "PatchbayRefusedFile",
        "kind": "LinkedField",
        "name": "refusedPatches",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "idOrFile",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "reason",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "PatchbayPatch",
        "kind": "LinkedField",
        "name": "patches",
        "plural": true,
        "selections": [
          (v0/*:: as any*/),
          (v1/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "enabled",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "archetype",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "mounted",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "PatchbayCable",
            "kind": "LinkedField",
            "name": "cables",
            "plural": true,
            "selections": [
              (v0/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "fromJack",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "fromJackProduced",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "toJack",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "PatchbayOutJackParts",
                "kind": "LinkedField",
                "name": "from",
                "plural": false,
                "selections": [
                  (v2/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "port",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "PatchbayInJackParts",
                "kind": "LinkedField",
                "name": "to",
                "plural": false,
                "selections": [
                  (v2/*:: as any*/)
                ],
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "wake",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "whenFilter",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "excludeActor",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "gate",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "lastSubjectKey",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "lastFiredAt",
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "state",
        "plural": false,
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
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "absent",
                "storageKey": null
              }
            ],
            "type": "PatchbayStateAbsent",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "loaded",
                "storageKey": null
              }
            ],
            "type": "PatchbayStateLoaded",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v3/*:: as any*/),
            "type": "PatchbayStateMalformed",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v3/*:: as any*/),
            "type": "PatchbayStateUnreadable",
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
    "name": "LanesPatchLinksQuery",
    "selections": (v4/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "LanesPatchLinksQuery",
    "selections": (v4/*:: as any*/)
  },
  "params": {
    "cacheID": "e0330ec9fa859aae5963ea33fcfdcf16",
    "id": null,
    "metadata": {},
    "name": "LanesPatchLinksQuery",
    "operationKind": "query",
    "text": "query LanesPatchLinksQuery {\n  patchbay {\n    aiCoverAvailable\n    refusedPatches {\n      idOrFile\n      reason\n    }\n    patches {\n      id\n      name\n      enabled\n      archetype\n      mounted\n      cables {\n        id\n        fromJack\n        fromJackProduced\n        toJack\n        from {\n          module {\n            kind\n            name\n            runId\n            installationId\n          }\n          port\n        }\n        to {\n          module {\n            kind\n            name\n            runId\n            installationId\n          }\n        }\n        wake\n        whenFilter\n        excludeActor\n        gate\n        lastSubjectKey\n        lastFiredAt\n      }\n    }\n    state {\n      __typename\n      ... on PatchbayStateAbsent {\n        absent\n      }\n      ... on PatchbayStateLoaded {\n        loaded\n      }\n      ... on PatchbayStateMalformed {\n        detail\n      }\n      ... on PatchbayStateUnreadable {\n        detail\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "4157e3c6560f816508b6051062bea36e";

export default node;
