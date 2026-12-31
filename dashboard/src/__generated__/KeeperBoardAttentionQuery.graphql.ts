/**
 * @generated SignedSource<<8dde0b4f52e2359c41cea2ded8f92c97>>
 * @relayHash 112734c5782d0338e60ba6d1dbf6b53f
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 41c86829c00d5b124bafa4ccf14bbf35d45b5fae34139c7206f166aecd19a661

import { ConcreteRequest } from 'relay-runtime';
export type KeeperBoardAttentionHeldReason = "CANDIDATE_MEMBERSHIP_CONFLICT" | "DURABLE_PARTITION_INVARIANT" | "EXACT_COMPLETION_FAILED" | "EXACT_EXECUTION_QUARANTINED" | "EXACT_FLOW_BOOKKEEPING_FAILED" | "EXACT_FLOW_REPLAYED" | "UNEXPECTED_WORKER_FAILURE" | "%future added value";
export type KeeperBoardAttentionLedger = "CANDIDATE" | "PARTITION" | "%future added value";
export type KeeperBoardAttentionQuery$variables = {
  keeper: string;
};
export type KeeperBoardAttentionQuery$data = {
  readonly keeperBoardAttention: {
    readonly errors: ReadonlyArray<{
      readonly __typename: "KeeperBoardAttentionLedgerUnavailable";
      readonly keeperName: string;
      readonly ledger: KeeperBoardAttentionLedger;
    } | {
      readonly __typename: "KeeperBoardAttentionRowsUnreadable";
      readonly keeperName: string;
      readonly ledger: KeeperBoardAttentionLedger;
      readonly rows: number;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    }>;
    readonly keepers: ReadonlyArray<{
      readonly failed: {
        readonly count: number;
        readonly latestFailedAt: number;
      } | null | undefined;
      readonly held: ReadonlyArray<{
        readonly count: number;
        readonly latestBlockedAt: number;
        readonly reason: KeeperBoardAttentionHeldReason;
      }>;
      readonly keeperName: string;
      readonly waiting: {
        readonly count: number;
        readonly oldestCreatedAt: number;
      } | null | undefined;
    }>;
  };
};
export type KeeperBoardAttentionQuery = {
  response: KeeperBoardAttentionQuery$data;
  variables: KeeperBoardAttentionQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "keeper"
  }
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keeperName",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "count",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "ledger",
  "storageKey": null
},
v4 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "keeper",
        "variableName": "keeper"
      }
    ],
    "concreteType": "KeeperBoardAttention",
    "kind": "LinkedField",
    "name": "keeperBoardAttention",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "KeeperBoardAttentionKeeper",
        "kind": "LinkedField",
        "name": "keepers",
        "plural": true,
        "selections": [
          (v1/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "concreteType": "KeeperBoardAttentionWaiting",
            "kind": "LinkedField",
            "name": "waiting",
            "plural": false,
            "selections": [
              (v2/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "oldestCreatedAt",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "KeeperBoardAttentionFailed",
            "kind": "LinkedField",
            "name": "failed",
            "plural": false,
            "selections": [
              (v2/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "latestFailedAt",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "KeeperBoardAttentionHeld",
            "kind": "LinkedField",
            "name": "held",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "reason",
                "storageKey": null
              },
              (v2/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "latestBlockedAt",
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
        "name": "errors",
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
              (v3/*:: as any*/)
            ],
            "type": "KeeperBoardAttentionLedgerUnavailable",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              (v1/*:: as any*/),
              (v3/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "rows",
                "storageKey": null
              }
            ],
            "type": "KeeperBoardAttentionRowsUnreadable",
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
    "name": "KeeperBoardAttentionQuery",
    "selections": (v4/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "KeeperBoardAttentionQuery",
    "selections": (v4/*:: as any*/)
  },
  "params": {
    "cacheID": "112734c5782d0338e60ba6d1dbf6b53f",
    "id": "41c86829c00d5b124bafa4ccf14bbf35d45b5fae34139c7206f166aecd19a661",
    "metadata": {},
    "name": "KeeperBoardAttentionQuery",
    "operationKind": "query",
    "text": "query KeeperBoardAttentionQuery(\n  $keeper: String!\n) {\n  keeperBoardAttention(keeper: $keeper) {\n    keepers {\n      keeperName\n      waiting {\n        count\n        oldestCreatedAt\n      }\n      failed {\n        count\n        latestFailedAt\n      }\n      held {\n        reason\n        count\n        latestBlockedAt\n      }\n    }\n    errors {\n      __typename\n      ... on KeeperBoardAttentionLedgerUnavailable {\n        keeperName\n        ledger\n      }\n      ... on KeeperBoardAttentionRowsUnreadable {\n        keeperName\n        ledger\n        rows\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "77dc68c0dedec702574df387dea50655";

export default node;
