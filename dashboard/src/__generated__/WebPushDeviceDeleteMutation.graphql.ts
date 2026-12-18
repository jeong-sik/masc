/**
 * @generated SignedSource<<bea42c622d1d10671168473d85d9ac99>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type WebPushDeviceDeleteMutation$variables = {
  id: string;
};
export type WebPushDeviceDeleteMutation$data = {
  readonly deleteWebPushSubscription: boolean;
};
export type WebPushDeviceDeleteMutation = {
  response: WebPushDeviceDeleteMutation$data;
  variables: WebPushDeviceDeleteMutation$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "id"
  }
],
v1 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "id",
        "variableName": "id"
      }
    ],
    "kind": "ScalarField",
    "name": "deleteWebPushSubscription",
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "WebPushDeviceDeleteMutation",
    "selections": (v1/*:: as any*/),
    "type": "Mutation",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "WebPushDeviceDeleteMutation",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "f61a99fff0d5f2fd6010f5a37507db65",
    "id": null,
    "metadata": {},
    "name": "WebPushDeviceDeleteMutation",
    "operationKind": "mutation",
    "text": "mutation WebPushDeviceDeleteMutation(\n  $id: String!\n) {\n  deleteWebPushSubscription(id: $id)\n}\n"
  }
};
})();

(node as any).hash = "b389696ed0da034eeb345f52cf4c776a";

export default node;
