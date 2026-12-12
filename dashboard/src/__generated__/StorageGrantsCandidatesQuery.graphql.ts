/**
 * @generated SignedSource<<674600ec3287f1f81d1a5abb7536198e>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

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
    "cacheID": "3e99cf5014727e8d120cdc6f5ffc9de3",
    "id": null,
    "metadata": {},
    "name": "StorageGrantsCandidatesQuery",
    "operationKind": "query",
    "text": "query StorageGrantsCandidatesQuery {\n  sharedStorageCandidates {\n    keeperName\n    keeperRevision\n  }\n}\n"
  }
};
})();

(node as any).hash = "52385fbdd812036437e68864ce5c1e6e";

export default node;
