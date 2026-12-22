/**
 * @generated SignedSource<<660ff86448396496882a1a0178a9f53c>>
 * @relayHash 7c7946428b2edd05ae03529d666da91e
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID bae9d399b50b7ea8ad1e610c64cb3658aa954c8014ad7a9320f21a9f0900d241

import { ConcreteRequest } from 'relay-runtime';
export type KeeperIdentityConnectionState = "OFF" | "ON" | "UNREADABLE" | "%future added value";
export type KeeperIdentityConnectionsQuery$variables = {
  keepers: ReadonlyArray<string>;
};
export type KeeperIdentityConnectionsQuery$data = {
  readonly keeperIdentityConnections: ReadonlyArray<{
    readonly connections: ReadonlyArray<{
      readonly detail: string | null | undefined;
      readonly providerId: string;
      readonly providerLabel: string;
      readonly state: KeeperIdentityConnectionState;
    }>;
    readonly keeper: string;
  }>;
};
export type KeeperIdentityConnectionsQuery = {
  response: KeeperIdentityConnectionsQuery$data;
  variables: KeeperIdentityConnectionsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "keepers"
  }
],
v1 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "keepers",
        "variableName": "keepers"
      }
    ],
    "concreteType": "KeeperIdentityConnections",
    "kind": "LinkedField",
    "name": "keeperIdentityConnections",
    "plural": true,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "keeper",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "KeeperIdentityAttachment",
        "kind": "LinkedField",
        "name": "connections",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "providerId",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "providerLabel",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "state",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "detail",
            "storageKey": null
          }
        ],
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
    "name": "KeeperIdentityConnectionsQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "KeeperIdentityConnectionsQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "7c7946428b2edd05ae03529d666da91e",
    "id": "bae9d399b50b7ea8ad1e610c64cb3658aa954c8014ad7a9320f21a9f0900d241",
    "metadata": {},
    "name": "KeeperIdentityConnectionsQuery",
    "operationKind": "query",
    "text": "query KeeperIdentityConnectionsQuery(\n  $keepers: [String!]!\n) {\n  keeperIdentityConnections(keepers: $keepers) {\n    keeper\n    connections {\n      providerId\n      providerLabel\n      state\n      detail\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "87415c28aca0b894a0ad455b03f24cf8";

export default node;
