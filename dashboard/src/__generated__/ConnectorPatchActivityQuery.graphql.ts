/**
 * @generated SignedSource<<5d3a92c3bbae7d58017efd0cf2fb7b76>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type PatchbayDeliveryStatus = "AUTHORITY_CHANGED" | "AUTHORITY_UNAVAILABLE" | "AUTHORITY_UNVERIFIED" | "AWAITING_RECEIPT" | "OUTCOME_UNKNOWN" | "READY" | "RECEIVER_REFUSED" | "REQUEST_TARGET_CONFLICT" | "WORKER_NOT_READY" | "%future added value";
export type ConnectorPatchActivityQuery$variables = Record<PropertyKey, never>;
export type ConnectorPatchActivityQuery$data = {
  readonly patchbay: {
    readonly patches: ReadonlyArray<{
      readonly cables: ReadonlyArray<{
        readonly fromJack: string;
        readonly id: string;
        readonly lastFiredAt: number | null | undefined;
        readonly toJack: string;
      }>;
      readonly id: string;
      readonly name: string;
    }>;
    readonly pendingDeliveries: ReadonlyArray<{
      readonly cableId: string;
      readonly deliveryId: string;
      readonly fromJack: string | null | undefined;
      readonly patchId: string;
      readonly plannedAt: number;
      readonly status: PatchbayDeliveryStatus;
      readonly toJack: string | null | undefined;
    }> | null | undefined;
    readonly refusedPatches: ReadonlyArray<{
      readonly idOrFile: string;
    }>;
    readonly state: {
      readonly __typename: string;
    };
  };
};
export type ConnectorPatchActivityQuery = {
  response: ConnectorPatchActivityQuery$data;
  variables: ConnectorPatchActivityQuery$variables;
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
  "name": "fromJack",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "toJack",
  "storageKey": null
},
v3 = [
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
          }
        ],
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
            "concreteType": "PatchbayCable",
            "kind": "LinkedField",
            "name": "cables",
            "plural": true,
            "selections": [
              (v0/*:: as any*/),
              (v1/*:: as any*/),
              (v2/*:: as any*/),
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
        "concreteType": "PatchbayPendingDelivery",
        "kind": "LinkedField",
        "name": "pendingDeliveries",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "deliveryId",
            "storageKey": null
          },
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
          (v1/*:: as any*/),
          (v2/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "plannedAt",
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
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "ConnectorPatchActivityQuery",
    "selections": (v3/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "ConnectorPatchActivityQuery",
    "selections": (v3/*:: as any*/)
  },
  "params": {
    "cacheID": "29160c9ad6ef83b53532929bf29b17cb",
    "id": null,
    "metadata": {},
    "name": "ConnectorPatchActivityQuery",
    "operationKind": "query",
    "text": "query ConnectorPatchActivityQuery {\n  patchbay {\n    state {\n      __typename\n    }\n    refusedPatches {\n      idOrFile\n    }\n    patches {\n      id\n      name\n      cables {\n        id\n        fromJack\n        toJack\n        lastFiredAt\n      }\n    }\n    pendingDeliveries {\n      deliveryId\n      patchId\n      cableId\n      fromJack\n      toJack\n      plannedAt\n      status\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "6835254bff46d2c509092a253598ece0";

export default node;
