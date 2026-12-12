/**
 * @generated SignedSource<<0cccad5610a0fbb2ebcd52fefd05a68c>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type SharedStorageGrantAction = "ALLOW_READ" | "ALLOW_READ_WRITE" | "REVOKE" | "%future added value";
export type SharedStorageGrantOutcome = "ADDON_CHANGED" | "DIRECTORY_UNAVAILABLE" | "KEEPER_CHANGED" | "REGISTRATION_CHANGED" | "SAVED" | "UNCONFIRMED" | "%future added value";
export type StorageGrantsChangeMutation$variables = {
  action: SharedStorageGrantAction;
  expectedRevision: string;
  keeperName: string;
  keeperRevision?: string | null | undefined;
  storage: string;
};
export type StorageGrantsChangeMutation$data = {
  readonly changeSharedStorageGrant: SharedStorageGrantOutcome;
};
export type StorageGrantsChangeMutation = {
  response: StorageGrantsChangeMutation$data;
  variables: StorageGrantsChangeMutation$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "action"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "expectedRevision"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "keeperName"
},
v3 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "keeperRevision"
},
v4 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "storage"
},
v5 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "action",
        "variableName": "action"
      },
      {
        "kind": "Variable",
        "name": "expectedRevision",
        "variableName": "expectedRevision"
      },
      {
        "kind": "Variable",
        "name": "keeperName",
        "variableName": "keeperName"
      },
      {
        "kind": "Variable",
        "name": "keeperRevision",
        "variableName": "keeperRevision"
      },
      {
        "kind": "Variable",
        "name": "storage",
        "variableName": "storage"
      }
    ],
    "kind": "ScalarField",
    "name": "changeSharedStorageGrant",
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
    "name": "StorageGrantsChangeMutation",
    "selections": (v5/*:: as any*/),
    "type": "Mutation",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v4/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/),
      (v0/*:: as any*/),
      (v3/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "StorageGrantsChangeMutation",
    "selections": (v5/*:: as any*/)
  },
  "params": {
    "cacheID": "034fb3869d41258ebd183394b094bc7b",
    "id": null,
    "metadata": {},
    "name": "StorageGrantsChangeMutation",
    "operationKind": "mutation",
    "text": "mutation StorageGrantsChangeMutation(\n  $storage: String!\n  $expectedRevision: String!\n  $keeperName: String!\n  $action: SharedStorageGrantAction!\n  $keeperRevision: String\n) {\n  changeSharedStorageGrant(storage: $storage, expectedRevision: $expectedRevision, keeperName: $keeperName, action: $action, keeperRevision: $keeperRevision)\n}\n"
  }
};
})();

(node as any).hash = "081f4b591e6a92deab917b37c89451d1";

export default node;
