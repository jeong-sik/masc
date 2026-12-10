/**
 * @generated SignedSource<<72da2ec5c7b785846fb7e838965eb85f>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type PatchbayCableWakeStatus = "CANCELLED" | "DUE" | "EXPIRED" | "FAILED" | "RUNNING" | "SCHEDULED" | "SUCCEEDED" | "%future added value";
export type PatchbayCableWakesQuery$variables = {
  cableId: string;
  limit: number;
  patchId: string;
};
export type PatchbayCableWakesQuery$data = {
  readonly patchbayCableWakes: {
    readonly __typename: "PatchbayCableWakes";
    readonly newest: ReadonlyArray<{
      readonly dueAt: number;
      readonly keeperName: string | null | undefined;
      readonly requestedAt: number;
      readonly scheduleId: string;
      readonly status: PatchbayCableWakeStatus;
    }>;
    readonly total: number;
  } | {
    readonly __typename: "PatchbayCableWakesUnreadable";
    readonly detail: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type PatchbayCableWakesQuery = {
  response: PatchbayCableWakesQuery$data;
  variables: PatchbayCableWakesQuery$variables;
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
  "name": "limit"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "patchId"
},
v3 = [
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
        "name": "limit",
        "variableName": "limit"
      },
      {
        "kind": "Variable",
        "name": "patchId",
        "variableName": "patchId"
      }
    ],
    "concreteType": null,
    "kind": "LinkedField",
    "name": "patchbayCableWakes",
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
            "concreteType": "PatchbayCableWake",
            "kind": "LinkedField",
            "name": "newest",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "scheduleId",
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
                "name": "requestedAt",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "dueAt",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "status",
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "type": "PatchbayCableWakes",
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
        "type": "PatchbayCableWakesUnreadable",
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
      (v2/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "PatchbayCableWakesQuery",
    "selections": (v3/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v2/*:: as any*/),
      (v0/*:: as any*/),
      (v1/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "PatchbayCableWakesQuery",
    "selections": (v3/*:: as any*/)
  },
  "params": {
    "cacheID": "732c1ee104219c63b38c4bc5e9668fc8",
    "id": null,
    "metadata": {},
    "name": "PatchbayCableWakesQuery",
    "operationKind": "query",
    "text": "query PatchbayCableWakesQuery(\n  $patchId: String!\n  $cableId: String!\n  $limit: Int!\n) {\n  patchbayCableWakes(patchId: $patchId, cableId: $cableId, limit: $limit) {\n    __typename\n    ... on PatchbayCableWakes {\n      total\n      newest {\n        scheduleId\n        keeperName\n        requestedAt\n        dueAt\n        status\n      }\n    }\n    ... on PatchbayCableWakesUnreadable {\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "f193facad957864cb48f3f681dd0e340";

export default node;
