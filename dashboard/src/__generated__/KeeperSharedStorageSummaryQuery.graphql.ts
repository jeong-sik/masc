/**
 * @generated SignedSource<<73264f475e189b881a1e95d43cf0149e>>
 * @relayHash e389a6134527578e514356d35d808cca
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID e2cd8d51b17f88cf680eeb2ea224ec2393f5dea2c120b9468c10b4d05b8eb638

import { ConcreteRequest } from 'relay-runtime';
export type SharedStorageAccess = "READ" | "READ_WRITE" | "%future added value";
export type SharedStorageBackend = "LOCAL" | "S3" | "%future added value";
export type SharedStorageIdentity = "CURRENT" | "REPLACED" | "UNVERIFIED" | "%future added value";
export type KeeperSharedStorageSummaryQuery$variables = Record<PropertyKey, never>;
export type KeeperSharedStorageSummaryQuery$data = {
  readonly sharedStorage: ReadonlyArray<{
    readonly backend: SharedStorageBackend;
    readonly directoryVerified: boolean;
    readonly grants: ReadonlyArray<{
      readonly access: SharedStorageAccess;
      readonly identity: SharedStorageIdentity;
      readonly keeperName: string;
    }>;
    readonly name: string;
  }>;
};
export type KeeperSharedStorageSummaryQuery = {
  response: KeeperSharedStorageSummaryQuery$data;
  variables: KeeperSharedStorageSummaryQuery$variables;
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
        "name": "backend",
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
    "name": "KeeperSharedStorageSummaryQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "KeeperSharedStorageSummaryQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "e389a6134527578e514356d35d808cca",
    "id": "e2cd8d51b17f88cf680eeb2ea224ec2393f5dea2c120b9468c10b4d05b8eb638",
    "metadata": {},
    "name": "KeeperSharedStorageSummaryQuery",
    "operationKind": "query",
    "text": "query KeeperSharedStorageSummaryQuery {\n  sharedStorage {\n    name\n    backend\n    directoryVerified\n    grants {\n      keeperName\n      access\n      identity\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "82a3d15838094b22cf46693e10b352fe";

export default node;
