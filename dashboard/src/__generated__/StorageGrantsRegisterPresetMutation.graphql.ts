/**
 * @generated SignedSource<<c21d76bd18a2dba8e44065bf76532edd>>
 * @relayHash 66e5911c9c5006a9512f42ed16b69e8c
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 9c67ce572b0c387fcb8a2798d09f334ad74c12d19a0a7ce79e9ca75fb0fd4660

import { ConcreteRequest } from 'relay-runtime';
export type SharedStorageRegistrationOutcome = "ALREADY_REGISTERED" | "DIRECTORY_UNAVAILABLE" | "INVALID_NAME" | "INVALID_SUBFOLDER" | "PRESET_UNAVAILABLE" | "REGISTERED" | "UNCONFIRMED" | "%future added value";
export type StorageGrantsRegisterPresetMutation$variables = {
  name?: string | null | undefined;
  presetId: string;
  subfolder?: string | null | undefined;
};
export type StorageGrantsRegisterPresetMutation$data = {
  readonly registerSharedStoragePreset: SharedStorageRegistrationOutcome;
};
export type StorageGrantsRegisterPresetMutation = {
  response: StorageGrantsRegisterPresetMutation$data;
  variables: StorageGrantsRegisterPresetMutation$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "name"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "presetId"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "subfolder"
},
v3 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "name",
        "variableName": "name"
      },
      {
        "kind": "Variable",
        "name": "presetId",
        "variableName": "presetId"
      },
      {
        "kind": "Variable",
        "name": "subfolder",
        "variableName": "subfolder"
      }
    ],
    "kind": "ScalarField",
    "name": "registerSharedStoragePreset",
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
    "name": "StorageGrantsRegisterPresetMutation",
    "selections": (v3/*:: as any*/),
    "type": "Mutation",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v1/*:: as any*/),
      (v0/*:: as any*/),
      (v2/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "StorageGrantsRegisterPresetMutation",
    "selections": (v3/*:: as any*/)
  },
  "params": {
    "cacheID": "66e5911c9c5006a9512f42ed16b69e8c",
    "id": "9c67ce572b0c387fcb8a2798d09f334ad74c12d19a0a7ce79e9ca75fb0fd4660",
    "metadata": {},
    "name": "StorageGrantsRegisterPresetMutation",
    "operationKind": "mutation",
    "text": "mutation StorageGrantsRegisterPresetMutation(\n  $presetId: String!\n  $name: String\n  $subfolder: String\n) {\n  registerSharedStoragePreset(presetId: $presetId, name: $name, subfolder: $subfolder)\n}\n"
  }
};
})();

(node as any).hash = "f6ed2010c87c04c26036029c2e7ffa65";

export default node;
