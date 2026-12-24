/**
 * @generated SignedSource<<2ffd0db7bb96bc0a59439decb92b11a2>>
 * @relayHash 848f9469a99d442d80b19081917d129a
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 6264f95c1f9f55da8ee810219d8e3c0f416a1258ed04d4193c62c7ce123f0a70

import { ConcreteRequest } from 'relay-runtime';
export type GateSlackAppChannelsReadQuery$variables = {
  keeper: string;
};
export type GateSlackAppChannelsReadQuery$data = {
  readonly gateSlackAppChannels: ReadonlyArray<{
    readonly mappingId: string;
    readonly name: string;
  }>;
};
export type GateSlackAppChannelsReadQuery = {
  response: GateSlackAppChannelsReadQuery$data;
  variables: GateSlackAppChannelsReadQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "keeper"
  }
],
v1 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "keeper",
        "variableName": "keeper"
      }
    ],
    "concreteType": "GateConnectorNameMapping",
    "kind": "LinkedField",
    "name": "gateSlackAppChannels",
    "plural": true,
    "selections": [
      {
        "alias": "mappingId",
        "args": null,
        "kind": "ScalarField",
        "name": "id",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "name",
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
    "name": "GateSlackAppChannelsReadQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "GateSlackAppChannelsReadQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "848f9469a99d442d80b19081917d129a",
    "id": "6264f95c1f9f55da8ee810219d8e3c0f416a1258ed04d4193c62c7ce123f0a70",
    "metadata": {},
    "name": "GateSlackAppChannelsReadQuery",
    "operationKind": "query",
    "text": "query GateSlackAppChannelsReadQuery(\n  $keeper: String!\n) {\n  gateSlackAppChannels(keeper: $keeper) {\n    mappingId: id\n    name\n  }\n}\n"
  }
};
})();

(node as any).hash = "c19e4a9f90a37003ab45a226f3bc5e21";

export default node;
