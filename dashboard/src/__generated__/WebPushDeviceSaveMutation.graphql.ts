/**
 * @generated SignedSource<<a85c1782e7031886df0f7e63dff30096>>
 * @relayHash 406fe57621aeccb30efe46bef70bc9dc
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID ef5f31ff5dc97876ea6a9fd782b00b9f94250d3322194931081ae0c6442cdbf9

import { ConcreteRequest } from 'relay-runtime';
export type WebPushDeviceSaveMutation$variables = {
  auth: string;
  endpoint: string;
  p256dh: string;
};
export type WebPushDeviceSaveMutation$data = {
  readonly saveWebPushSubscription: {
    readonly id: string;
  };
};
export type WebPushDeviceSaveMutation = {
  response: WebPushDeviceSaveMutation$data;
  variables: WebPushDeviceSaveMutation$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "auth"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "endpoint"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "p256dh"
  }
],
v1 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "auth",
        "variableName": "auth"
      },
      {
        "kind": "Variable",
        "name": "endpoint",
        "variableName": "endpoint"
      },
      {
        "kind": "Variable",
        "name": "p256dh",
        "variableName": "p256dh"
      }
    ],
    "concreteType": "WebPushSubscription",
    "kind": "LinkedField",
    "name": "saveWebPushSubscription",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "id",
        "storageKey": null
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "WebPushDeviceSaveMutation",
    "selections": (v1/*:: as any*/),
    "type": "Mutation",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "WebPushDeviceSaveMutation",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "406fe57621aeccb30efe46bef70bc9dc",
    "id": "ef5f31ff5dc97876ea6a9fd782b00b9f94250d3322194931081ae0c6442cdbf9",
    "metadata": {},
    "name": "WebPushDeviceSaveMutation",
    "operationKind": "mutation",
    "text": "mutation WebPushDeviceSaveMutation(\n  $auth: String!\n  $endpoint: String!\n  $p256dh: String!\n) {\n  saveWebPushSubscription(auth: $auth, endpoint: $endpoint, p256dh: $p256dh) {\n    id\n  }\n}\n"
  }
};
})();

(node as any).hash = "c79977fd627d28d9724ebadb1ff56235";

export default node;
