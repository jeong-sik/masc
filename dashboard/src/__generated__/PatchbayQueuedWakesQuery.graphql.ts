/**
 * @generated SignedSource<<ed3f53e41cc09d4abc7aa3ba67dc6c68>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type PatchbayQueuedWakesQuery$variables = Record<PropertyKey, never>;
export type PatchbayQueuedWakesQuery$data = {
  readonly patchbayQueuedWakes: {
    readonly __typename: "PatchbayQueuedWakes";
    readonly unreadQueues: ReadonlyArray<{
      readonly detail: string;
      readonly keeperName: string;
    }>;
    readonly wakes: ReadonlyArray<{
      readonly cableId: string;
      readonly keeperName: string;
      readonly patchId: string;
      readonly queuedAt: number;
      readonly scheduleId: string;
    }>;
  } | {
    readonly __typename: "PatchbayQueuedWakesUnreadable";
    readonly detail: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type PatchbayQueuedWakesQuery = {
  response: PatchbayQueuedWakesQuery$data;
  variables: PatchbayQueuedWakesQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keeperName",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "detail",
  "storageKey": null
},
v2 = [
  {
    "alias": null,
    "args": null,
    "concreteType": null,
    "kind": "LinkedField",
    "name": "patchbayQueuedWakes",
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
            "concreteType": "PatchbayQueuedWake",
            "kind": "LinkedField",
            "name": "wakes",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "patchId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "cableId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "scheduleId",
                "storageKey": null
              },
              (v0/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "queuedAt",
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "PatchbayUnreadKeeperQueue",
            "kind": "LinkedField",
            "name": "unreadQueues",
            "plural": true,
            "selections": [
              (v0/*:: as any*/),
              (v1/*:: as any*/)
            ],
            "storageKey": null
          }
        ],
        "type": "PatchbayQueuedWakes",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          (v1/*:: as any*/)
        ],
        "type": "PatchbayQueuedWakesUnreadable",
        "abstractKey": null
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
    "name": "PatchbayQueuedWakesQuery",
    "selections": (v2/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "PatchbayQueuedWakesQuery",
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "cacheID": "140399cb2a13f73a1468959daf6d9861",
    "id": null,
    "metadata": {},
    "name": "PatchbayQueuedWakesQuery",
    "operationKind": "query",
    "text": "query PatchbayQueuedWakesQuery {\n  patchbayQueuedWakes {\n    __typename\n    ... on PatchbayQueuedWakes {\n      wakes {\n        patchId\n        cableId\n        scheduleId\n        keeperName\n        queuedAt\n      }\n      unreadQueues {\n        keeperName\n        detail\n      }\n    }\n    ... on PatchbayQueuedWakesUnreadable {\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "cf03f2f70d934c83d3c0132a529a16e5";

export default node;
