/**
 * @generated SignedSource<<4a6267616630e73f3206540c00916d4e>>
 * @relayHash 2c44c8e7dad5fc2c96d25d17e91d3271
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID efda9a1227a354eab3095229eb200e903a07fd9c363773ea34652f5d34162050

import { ConcreteRequest } from 'relay-runtime';
export type WebPushDeviceListQuery$variables = Record<PropertyKey, never>;
export type WebPushDeviceListQuery$data = {
  readonly webPushKey: string;
  readonly webPushSubscriptions: ReadonlyArray<{
    readonly account: string;
    readonly endpointDigest: string;
    readonly id: string;
    readonly origin: string;
    readonly savedAt: number;
  }>;
};
export type WebPushDeviceListQuery = {
  response: WebPushDeviceListQuery$data;
  variables: WebPushDeviceListQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "webPushKey",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "concreteType": "WebPushSubscription",
    "kind": "LinkedField",
    "name": "webPushSubscriptions",
    "plural": true,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "id",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "origin",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "account",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "savedAt",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "endpointDigest",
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
    "name": "WebPushDeviceListQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "WebPushDeviceListQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "2c44c8e7dad5fc2c96d25d17e91d3271",
    "id": "efda9a1227a354eab3095229eb200e903a07fd9c363773ea34652f5d34162050",
    "metadata": {},
    "name": "WebPushDeviceListQuery",
    "operationKind": "query",
    "text": "query WebPushDeviceListQuery {\n  webPushKey\n  webPushSubscriptions {\n    id\n    origin\n    account\n    savedAt\n    endpointDigest\n  }\n}\n"
  }
};
})();

(node as any).hash = "efe60c1685be3a862d009756b2404b50";

export default node;
