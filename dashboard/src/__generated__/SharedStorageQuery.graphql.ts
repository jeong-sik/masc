/**
 * @generated SignedSource<<68abd75daa9413c9b0999d297082f205>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type SharedStorageAccess = "READ" | "READ_WRITE" | "%future added value";
export type SharedStorageIdentity = "CURRENT" | "REPLACED" | "UNVERIFIED" | "%future added value";
export type SharedStorageQuery$variables = Record<PropertyKey, never>;
export type SharedStorageQuery$data = {
  readonly sharedStorage: ReadonlyArray<{
    readonly directoryVerified: boolean;
    readonly grants: ReadonlyArray<{
      readonly access: SharedStorageAccess;
      readonly identity: SharedStorageIdentity;
      readonly keeperName: string;
    }>;
    readonly name: string;
    readonly path: string;
    readonly revision: string;
  }>;
};
export type SharedStorageQuery = {
  response: SharedStorageQuery$data;
  variables: SharedStorageQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "SharedStorageFolder",
    "kind": "LinkedField",
    "name": "sharedStorage",
    "plural": true,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "name",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "path",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "revision",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "directoryVerified",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "SharedStorageGrant",
        "kind": "LinkedField",
        "name": "grants",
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
            "name": "access",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "identity",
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
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "SharedStorageQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "SharedStorageQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "bd317c645a50b49c45c9223481b6e49f",
    "id": null,
    "metadata": {},
    "name": "SharedStorageQuery",
    "operationKind": "query",
    "text": "query SharedStorageQuery {\n  sharedStorage {\n    name\n    path\n    revision\n    directoryVerified\n    grants {\n      keeperName\n      access\n      identity\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "f99ef12a79d860fd3f7f1f0800e19365";

export default node;
