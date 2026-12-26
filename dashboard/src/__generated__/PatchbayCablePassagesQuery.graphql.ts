/**
 * @generated SignedSource<<c090063fe0f0a8dffd5671f6fbb592ee>>
 * @relayHash d60262941ec6b7aaf3fec308fb112f92
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID f41d1b1a77385f147d798c7a2ffb5c8250d93ef5b6cb2276fc9204bc46d3928c

import { ConcreteRequest } from 'relay-runtime';
export type KeeperTurnOutcome = "CANCELLED" | "CLOSE_MISSING" | "COMPLETED" | "ERRORED" | "PROCESS_EXITED" | "ROLLED_OVER" | "SAVE_FAILED" | "STALE_SAVE" | "%future added value";
export type PatchbayPassageOutcome = "ALREADY_HELD" | "DELIVERED" | "UNDELIVERED" | "%future added value";
export type PatchbayUndeliveredReason = "ADDON_AMBIGUOUS" | "ADDON_NOT_LIVE" | "GATE_SHUT" | "GATE_UNREAD" | "GOAL_LINKS_UNREAD" | "GROUP_MEMBERS_UNREAD" | "KEEPER_ABSENT" | "KEEPER_OWNER_UNREAD" | "NO_GROUP_MEMBER" | "NO_POINTER" | "OPERATOR_PATCH_REQUIRED" | "OWNER_MISMATCH" | "PATCH_OWNER_INACTIVE" | "QUORUM_SHORT" | "RECEIVER_REFUSED" | "SELF_RUNNING_LOOP" | "WRITER_FILTERED" | "%future added value";
export type PatchbayCablePassagesQuery$variables = {
  cableId: string;
  fromJack: string;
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
      readonly turnCallsUntil: number | null | undefined;
      readonly turnClosedAt: number | null | undefined;
      readonly turnLogUnreadable: boolean;
      readonly turnOpenedAt: number | null | undefined;
      readonly turnOutcome: KeeperTurnOutcome | null | undefined;
      readonly turnRef: string | null | undefined;
      readonly undelivered: PatchbayUndeliveredReason | null | undefined;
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
  "name": "limit"
},
v3 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "patchId"
},
v4 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "toJack"
},
v5 = [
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
        "name": "limit",
        "variableName": "limit"
      },
      {
        "kind": "Variable",
        "name": "patchId",
        "variableName": "patchId"
      },
      {
        "kind": "Literal",
        "name": "readTurns",
        "value": true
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
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "outcome",
                "storageKey": null
              },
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
                "kind": "ScalarField",
                "name": "turnOpenedAt",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "turnClosedAt",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "turnCallsUntil",
                "storageKey": null
              },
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
                "name": "turnOutcome",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "turnLogUnreadable",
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
      (v4/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "PatchbayCablePassagesQuery",
    "selections": (v5/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v3/*:: as any*/),
      (v0/*:: as any*/),
      (v1/*:: as any*/),
      (v4/*:: as any*/),
      (v2/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "PatchbayCablePassagesQuery",
    "selections": (v5/*:: as any*/)
  },
  "params": {
    "cacheID": "d60262941ec6b7aaf3fec308fb112f92",
    "id": "f41d1b1a77385f147d798c7a2ffb5c8250d93ef5b6cb2276fc9204bc46d3928c",
    "metadata": {},
    "name": "PatchbayCablePassagesQuery",
    "operationKind": "query",
    "text": "query PatchbayCablePassagesQuery(\n  $patchId: String!\n  $cableId: String!\n  $fromJack: String!\n  $toJack: String!\n  $limit: Int!\n) {\n  patchbayCablePassages(patchId: $patchId, cableId: $cableId, fromJack: $fromJack, toJack: $toJack, limit: $limit, readTurns: true) {\n    __typename\n    ... on PatchbayCablePassageLines {\n      total\n      newest {\n        at\n        subjectKey\n        channelId\n        keeperName\n        outcome\n        undelivered\n        refusalDetail\n        inQueue\n        eventRef\n        turnOpenedAt\n        turnClosedAt\n        turnCallsUntil\n        turnRef\n        turnOutcome\n        turnLogUnreadable\n      }\n      waiting {\n        rowCount\n        oldestAt\n      }\n      unreadQueues\n    }\n    ... on PatchbayCablePassageLinesUnreadable {\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "7cb3f49dec00438ea88cf416ef1913c5";

export default node;
