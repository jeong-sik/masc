/**
 * @generated SignedSource<<d63d905058cc4d4bda26c2035e8ea602>>
 * @relayHash 896a6ad674966a3189fb37ab8eac3f97
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 72eb2dd16213816c1bc8f6c6003825cc7faab45cf0cd1e428c374c2924308e34

import { ConcreteRequest } from 'relay-runtime';
export type SharedStorageGrantAction = "ALLOW_READ" | "ALLOW_READ_WRITE" | "REVOKE" | "%future added value";
export type SharedStorageGrantOutcome = "ADDON_CHANGED" | "DIRECTORY_UNAVAILABLE" | "KEEPER_CHANGED" | "REGISTRATION_CHANGED" | "SAVED" | "UNCONFIRMED" | "%future added value";
export type StorageGrantsAddonMutation$variables = {
  action: SharedStorageGrantAction;
  expectedRevision: string;
  installationId: string;
  storage: string;
  workerRevision?: string | null | undefined;
};
export type StorageGrantsAddonMutation$data = {
  readonly changeSharedStorageAddonGrant: SharedStorageGrantOutcome;
};
export type StorageGrantsAddonMutation = {
  response: StorageGrantsAddonMutation$data;
  variables: StorageGrantsAddonMutation$variables;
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
  "name": "installationId"
},
v3 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "storage"
},
v4 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "workerRevision"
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
        "name": "installationId",
        "variableName": "installationId"
      },
      {
        "kind": "Variable",
        "name": "storage",
        "variableName": "storage"
      },
      {
        "kind": "Variable",
        "name": "workerRevision",
        "variableName": "workerRevision"
      }
    ],
    "kind": "ScalarField",
    "name": "changeSharedStorageAddonGrant",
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
    "name": "StorageGrantsAddonMutation",
    "selections": (v5/*:: as any*/),
    "type": "Mutation",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v3/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/),
      (v0/*:: as any*/),
      (v4/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "StorageGrantsAddonMutation",
    "selections": (v5/*:: as any*/)
  },
  "params": {
    "cacheID": "896a6ad674966a3189fb37ab8eac3f97",
    "id": "72eb2dd16213816c1bc8f6c6003825cc7faab45cf0cd1e428c374c2924308e34",
    "metadata": {},
    "name": "StorageGrantsAddonMutation",
    "operationKind": "mutation",
    "text": "mutation StorageGrantsAddonMutation(\n  $storage: String!\n  $expectedRevision: String!\n  $installationId: String!\n  $action: SharedStorageGrantAction!\n  $workerRevision: String\n) {\n  changeSharedStorageAddonGrant(storage: $storage, expectedRevision: $expectedRevision, installationId: $installationId, action: $action, workerRevision: $workerRevision)\n}\n"
  }
};
})();

(node as any).hash = "7829040ccdf97457853796859b1f3a1b";

export default node;
