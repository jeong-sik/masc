/**
 * @generated SignedSource<<d98445fa61c03f4a5e24953ca50f483c>>
 * @relayHash b2ae102b2d8909e6a5f8f4f1099bb29f
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 30aa684623c2ae5284834e975755a089fbe8b65604e9f9c6a783365052f3b2ab

import { ConcreteRequest } from 'relay-runtime';
export type KeeperTurnOutcome = "CANCELLED" | "CLOSE_MISSING" | "COMPLETED" | "ERRORED" | "PROCESS_EXITED" | "ROLLED_OVER" | "SAVE_FAILED" | "STALE_SAVE" | "%future added value";
export type PatchbayCableTurnActivity = "APPROVAL" | "BOARD" | "COLLABORATION" | "CONNECTOR" | "MIXED" | "NO_STIMULUS" | "OTHER" | "PATCHBAY" | "SCHEDULED" | "TASK" | "TOOL_RESULT" | "%future added value";
export type PatchbayCableTurnBoundary = "LOG_START" | "READ_ERROR" | "WINDOW_LIMIT" | "%future added value";
export type PatchbayPassageOutcome = "ALREADY_HELD" | "DELIVERED" | "UNDELIVERED" | "%future added value";
export type PatchbayUndeliveredReason = "ADDON_AMBIGUOUS" | "ADDON_NOT_LIVE" | "GATE_SHUT" | "GATE_UNREAD" | "GOAL_LINKS_UNREAD" | "GROUP_MEMBERS_UNREAD" | "KEEPER_ABSENT" | "KEEPER_OWNER_UNREAD" | "NO_GROUP_MEMBER" | "NO_POINTER" | "OPERATOR_PATCH_REQUIRED" | "OWNER_MISMATCH" | "PATCH_OWNER_INACTIVE" | "QUORUM_SHORT" | "RECEIVER_REFUSED" | "SELF_RUNNING_LOOP" | "WRITER_FILTERED" | "%future added value";
export type PatchbayPassagePageInput = {
  cursor?: string | null | undefined;
  outcome?: PatchbayPassageOutcome | null | undefined;
  search?: string | null | undefined;
  since?: number | null | undefined;
  until?: number | null | undefined;
};
export type PatchbayEarlierTurnsInput = {
  before: string;
  keeperName: string;
};
export type PatchbayCablePassagesQuery$variables = {
  cableId: string;
  earlier?: PatchbayEarlierTurnsInput | null | undefined;
  fromJack: string;
  historyForEvent?: string | null | undefined;
  limit: number;
  page?: PatchbayPassagePageInput | null | undefined;
  patchId: string;
  toJack: string;
};
export type PatchbayCablePassagesQuery$data = {
  readonly patchbayCablePassages: {
    readonly __typename: "PatchbayCablePassageLines";
    readonly currentCursor: string | null | undefined;
    readonly newest: ReadonlyArray<{
      readonly at: number;
      readonly channelId: string | null | undefined;
      readonly eventRef: string;
      readonly inQueue: boolean | null | undefined;
      readonly keeperName: string | null | undefined;
      readonly outcome: PatchbayPassageOutcome;
      readonly refusalDetail: string | null | undefined;
      readonly subjectKey: string;
      readonly turnHistory: {
        readonly attempts: ReadonlyArray<{
          readonly callsUntil: number;
          readonly closedAt: number;
          readonly openedAt: number;
          readonly outcome: KeeperTurnOutcome;
          readonly turnRef: string;
        }>;
        readonly before: string | null | undefined;
        readonly boundary: PatchbayCableTurnBoundary;
        readonly overlaps: ReadonlyArray<{
          readonly activity: PatchbayCableTurnActivity;
          readonly turn: {
            readonly callsUntil: number;
            readonly closedAt: number;
            readonly openedAt: number;
            readonly outcome: KeeperTurnOutcome;
            readonly turnRef: string;
          };
        }>;
        readonly runningRef: string | null | undefined;
        readonly runningSince: number | null | undefined;
      } | null | undefined;
      readonly undelivered: PatchbayUndeliveredReason | null | undefined;
      readonly verificationId: string | null | undefined;
    }>;
    readonly nextCursor: string | null | undefined;
    readonly total: number;
    readonly unreadQueues: ReadonlyArray<string>;
    readonly waiting: {
      readonly oldestAt: number | null | undefined;
      readonly rowCount: number;
    } | null | undefined;
  } | {
    readonly __typename: "PatchbayCablePassageLinesUnreadable";
    readonly detail: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type PatchbayCablePassagesQuery = {
  response: PatchbayCablePassagesQuery$data;
  variables: PatchbayCablePassagesQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "cableId"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "earlier"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "fromJack"
},
v3 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "historyForEvent"
},
v4 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "limit"
},
v5 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "page"
},
v6 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "patchId"
},
v7 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "toJack"
},
v8 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "outcome",
  "storageKey": null
},
v9 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "turnRef",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "openedAt",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "closedAt",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "callsUntil",
    "storageKey": null
  },
  (v8/*:: as any*/)
],
v10 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "cableId",
        "variableName": "cableId"
      },
      {
        "kind": "Variable",
        "name": "earlier",
        "variableName": "earlier"
      },
      {
        "kind": "Variable",
        "name": "fromJack",
        "variableName": "fromJack"
      },
      {
        "kind": "Variable",
        "name": "historyForEvent",
        "variableName": "historyForEvent"
      },
      {
        "kind": "Variable",
        "name": "limit",
        "variableName": "limit"
      },
      {
        "kind": "Variable",
        "name": "page",
        "variableName": "page"
      },
      {
        "kind": "Variable",
        "name": "patchId",
        "variableName": "patchId"
      },
      {
        "kind": "Variable",
        "name": "toJack",
        "variableName": "toJack"
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "patchbayCablePassages",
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
            "name": "total",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "currentCursor",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "nextCursor",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "PatchbayCablePassageLine",
            "kind": "LinkedField",
            "name": "newest",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "at",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "subjectKey",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "verificationId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "channelId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "keeperName",
                "storageKey": null
              },
              (v8/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "undelivered",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "refusalDetail",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "inQueue",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "eventRef",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "PatchbayCableTurnHistory",
                "kind": "LinkedField",
                "name": "turnHistory",
                "plural": false,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "runningSince",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "runningRef",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "boundary",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "before",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "PatchbayCableTurnOverlap",
                    "kind": "LinkedField",
                    "name": "overlaps",
                    "plural": true,
                    "selections": [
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
                        "concreteType": "PatchbayCableTurnAttempt",
                        "kind": "LinkedField",
                        "name": "turn",
                        "plural": false,
                        "selections": (v9/*:: as any*/),
                        "storageKey": null
                      }
                    ],
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "PatchbayCableTurnAttempt",
                    "kind": "LinkedField",
                    "name": "attempts",
                    "plural": true,
                    "selections": (v9/*:: as any*/),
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
            "concreteType": "PatchbayCableWaiting",
            "kind": "LinkedField",
            "name": "waiting",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "rowCount",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "oldestAt",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "unreadQueues",
            "storageKey": null
          }
        ],
        "type": "PatchbayCablePassageLines",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "detail",
            "storageKey": null
          }
        ],
        "type": "PatchbayCablePassageLinesUnreadable",
        "abstractKey": null
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/),
      (v3/*:: as any*/),
      (v4/*:: as any*/),
      (v5/*:: as any*/),
      (v6/*:: as any*/),
      (v7/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "PatchbayCablePassagesQuery",
    "selections": (v10/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v6/*:: as any*/),
      (v0/*:: as any*/),
      (v2/*:: as any*/),
      (v7/*:: as any*/),
      (v4/*:: as any*/),
      (v3/*:: as any*/),
      (v5/*:: as any*/),
      (v1/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "PatchbayCablePassagesQuery",
    "selections": (v10/*:: as any*/)
  },
  "params": {
    "cacheID": "b2ae102b2d8909e6a5f8f4f1099bb29f",
    "id": "30aa684623c2ae5284834e975755a089fbe8b65604e9f9c6a783365052f3b2ab",
    "metadata": {},
    "name": "PatchbayCablePassagesQuery",
    "operationKind": "query",
    "text": "query PatchbayCablePassagesQuery(\n  $patchId: String!\n  $cableId: String!\n  $fromJack: String!\n  $toJack: String!\n  $limit: Int!\n  $historyForEvent: String\n  $page: PatchbayPassagePageInput\n  $earlier: PatchbayEarlierTurnsInput\n) {\n  patchbayCablePassages(patchId: $patchId, cableId: $cableId, fromJack: $fromJack, toJack: $toJack, limit: $limit, historyForEvent: $historyForEvent, page: $page, earlier: $earlier) {\n    __typename\n    ... on PatchbayCablePassageLines {\n      total\n      currentCursor\n      nextCursor\n      newest {\n        at\n        subjectKey\n        verificationId\n        channelId\n        keeperName\n        outcome\n        undelivered\n        refusalDetail\n        inQueue\n        eventRef\n        turnHistory {\n          runningSince\n          runningRef\n          boundary\n          before\n          overlaps {\n            activity\n            turn {\n              turnRef\n              openedAt\n              closedAt\n              callsUntil\n              outcome\n            }\n          }\n          attempts {\n            turnRef\n            openedAt\n            closedAt\n            callsUntil\n            outcome\n          }\n        }\n      }\n      waiting {\n        rowCount\n        oldestAt\n      }\n      unreadQueues\n    }\n    ... on PatchbayCablePassageLinesUnreadable {\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "f31dadf39d5923973e5be9f0674aa734";

export default node;
