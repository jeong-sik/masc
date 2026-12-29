/**
 * @generated SignedSource<<1303dc54e24b00363eacf27b27977094>>
 * @relayHash 6aea0501e6476d5f9e7dd0587faacb38
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 2c1d03374037ae1b3916692e09a89ac5518e9d8b6231ca68dda25815adffd344

import { ConcreteRequest } from 'relay-runtime';
export type KeeperTurnOutcome = "CANCELLED" | "CLOSE_MISSING" | "COMPLETED" | "ERRORED" | "PROCESS_EXITED" | "ROLLED_OVER" | "SAVE_FAILED" | "STALE_SAVE" | "%future added value";
export type PatchbayCableTurnBoundary = "LOG_START" | "READ_ERROR" | "WINDOW_LIMIT" | "%future added value";
export type PatchbayPassageOutcome = "ALREADY_HELD" | "DELIVERED" | "UNDELIVERED" | "%future added value";
export type PatchbayUndeliveredReason = "ADDON_AMBIGUOUS" | "ADDON_NOT_LIVE" | "GATE_SHUT" | "GATE_UNREAD" | "GOAL_LINKS_UNREAD" | "GROUP_MEMBERS_UNREAD" | "KEEPER_ABSENT" | "KEEPER_OWNER_UNREAD" | "NO_GROUP_MEMBER" | "NO_POINTER" | "OPERATOR_PATCH_REQUIRED" | "OWNER_MISMATCH" | "PATCH_OWNER_INACTIVE" | "QUORUM_SHORT" | "RECEIVER_REFUSED" | "SELF_RUNNING_LOOP" | "WRITER_FILTERED" | "%future added value";
export type PatchbayCablePassagesQuery$variables = {
  cableId: string;
  fromJack: string;
  historyForEvent?: string | null | undefined;
  limit: number;
  patchId: string;
  toJack: string;
};
export type PatchbayCablePassagesQuery$data = {
  readonly patchbayCablePassages: {
    readonly __typename: "PatchbayCablePassageLines";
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
        readonly boundary: PatchbayCableTurnBoundary;
        readonly runningRef: string | null | undefined;
        readonly runningSince: number | null | undefined;
      } | null | undefined;
      readonly undelivered: PatchbayUndeliveredReason | null | undefined;
      readonly verificationId: string | null | undefined;
    }>;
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
  "name": "fromJack"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "historyForEvent"
},
v3 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "limit"
},
v4 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "patchId"
},
v5 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "toJack"
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "outcome",
  "storageKey": null
},
v7 = [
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
              (v6/*:: as any*/),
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
                    "concreteType": "PatchbayCableTurnAttempt",
                    "kind": "LinkedField",
                    "name": "attempts",
                    "plural": true,
                    "selections": [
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
                      (v6/*:: as any*/)
                    ],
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
      (v5/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "PatchbayCablePassagesQuery",
    "selections": (v7/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v4/*:: as any*/),
      (v0/*:: as any*/),
      (v1/*:: as any*/),
      (v5/*:: as any*/),
      (v3/*:: as any*/),
      (v2/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "PatchbayCablePassagesQuery",
    "selections": (v7/*:: as any*/)
  },
  "params": {
    "cacheID": "6aea0501e6476d5f9e7dd0587faacb38",
    "id": "2c1d03374037ae1b3916692e09a89ac5518e9d8b6231ca68dda25815adffd344",
    "metadata": {},
    "name": "PatchbayCablePassagesQuery",
    "operationKind": "query",
    "text": "query PatchbayCablePassagesQuery(\n  $patchId: String!\n  $cableId: String!\n  $fromJack: String!\n  $toJack: String!\n  $limit: Int!\n  $historyForEvent: String\n) {\n  patchbayCablePassages(patchId: $patchId, cableId: $cableId, fromJack: $fromJack, toJack: $toJack, limit: $limit, historyForEvent: $historyForEvent) {\n    __typename\n    ... on PatchbayCablePassageLines {\n      total\n      newest {\n        at\n        subjectKey\n        verificationId\n        channelId\n        keeperName\n        outcome\n        undelivered\n        refusalDetail\n        inQueue\n        eventRef\n        turnHistory {\n          runningSince\n          runningRef\n          boundary\n          attempts {\n            turnRef\n            openedAt\n            closedAt\n            callsUntil\n            outcome\n          }\n        }\n      }\n      waiting {\n        rowCount\n        oldestAt\n      }\n      unreadQueues\n    }\n    ... on PatchbayCablePassageLinesUnreadable {\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "765f3da02b53340676ed92b120acb9fd";

export default node;
