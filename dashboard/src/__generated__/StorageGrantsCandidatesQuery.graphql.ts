/**
 * @generated SignedSource<<b62f988ba53e52bcdd8c5a3382f5fb36>>
 * @relayHash 3e99cf5014727e8d120cdc6f5ffc9de3
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 80c1c88d585d2c8b4a10e6395000e5d1521c5ad326caeb5085bef7b063a0ac55

import { ConcreteRequest } from 'relay-runtime';
export type StorageGrantsCandidatesQuery$variables = Record<PropertyKey, never>;
export type StorageGrantsCandidatesQuery$data = {
  readonly sharedStorageCandidates: ReadonlyArray<{
    readonly keeperName: string;
    readonly keeperRevision: string;
  }>;
};
export type StorageGrantsCandidatesQuery = {
  response: StorageGrantsCandidatesQuery$data;
  variables: StorageGrantsCandidatesQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "SharedStorageCandidate",
    "kind": "LinkedField",
    "name": "sharedStorageCandidates",
    "plural": true,
    "selections": [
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
        "name": "keeperRevision",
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
    "name": "StorageGrantsCandidatesQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "StorageGrantsCandidatesQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "id": "80c1c88d585d2c8b4a10e6395000e5d1521c5ad326caeb5085bef7b063a0ac55",
    "metadata": {},
    "name": "StorageGrantsCandidatesQuery",
    "operationKind": "query",
    "text": null
  }
};
})();

(node as any).hash = "52385fbdd812036437e68864ce5c1e6e";

export default node;
