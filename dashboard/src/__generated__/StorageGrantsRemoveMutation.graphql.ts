/**
 * @generated SignedSource<<ccdd0c18165cdfb46d0aa4e70004d54e>>
 * @relayHash 3c5a4516dec19664c04c27c94691da13
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 6b0e4c0645d84d37da276314659f69393ab62101ea2c7a6ae9c0cfc220eb753f

import { ConcreteRequest } from 'relay-runtime';
export type SharedStorageRemoveOutcome = "REGISTRATION_CHANGED" | "REMOVED" | "UNCONFIRMED" | "%future added value";
export type StorageGrantsRemoveMutation$variables = {
  expectedRevision: string;
  storage: string;
};
export type StorageGrantsRemoveMutation$data = {
  readonly removeSharedStorage: SharedStorageRemoveOutcome;
};
export type StorageGrantsRemoveMutation = {
  response: StorageGrantsRemoveMutation$data;
  variables: StorageGrantsRemoveMutation$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "expectedRevision"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "storage"
},
v2 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "expectedRevision",
        "variableName": "expectedRevision"
      },
      {
        "kind": "Variable",
        "name": "storage",
        "variableName": "storage"
      }
    ],
    "kind": "ScalarField",
    "name": "removeSharedStorage",
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "StorageGrantsRemoveMutation",
    "selections": (v2/*:: as any*/),
    "type": "Mutation",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v1/*:: as any*/),
      (v0/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "StorageGrantsRemoveMutation",
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "cacheID": "3c5a4516dec19664c04c27c94691da13",
    "id": "6b0e4c0645d84d37da276314659f69393ab62101ea2c7a6ae9c0cfc220eb753f",
    "metadata": {},
    "name": "StorageGrantsRemoveMutation",
    "operationKind": "mutation",
    "text": "mutation StorageGrantsRemoveMutation(\n  $storage: String!\n  $expectedRevision: String!\n) {\n  removeSharedStorage(storage: $storage, expectedRevision: $expectedRevision)\n}\n"
  }
};
})();

(node as any).hash = "e4a2bf5308628b447c8a334cfb883323";

export default node;
