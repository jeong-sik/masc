/**
 * @generated SignedSource<<df3f2435e2ff94b2b0e1c1df6d87e89f>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type SharedStorageAccess = "READ" | "READ_WRITE" | "%future added value";
export type SharedStorageIdentity = "CURRENT" | "REPLACED" | "UNVERIFIED" | "%future added value";
export type SharedStorageProvider = "DROPBOX" | "EXTERNAL_DRIVE" | "GOOGLE_DRIVE" | "ICLOUD" | "LOCAL" | "ONEDRIVE" | "%future added value";
export type SharedStorageQuery$variables = Record<PropertyKey, never>;
export type SharedStorageQuery$data = {
  readonly sharedStorage: ReadonlyArray<{
    readonly directoryVerified: boolean;
    readonly grants: ReadonlyArray<{
      readonly access: SharedStorageAccess;
      readonly identity: SharedStorageIdentity;
      readonly keeperName: string;
    }>;
    readonly laneGrants: ReadonlyArray<{
      readonly access: SharedStorageAccess;
      readonly installationId: string;
      readonly workerRevision: string;
    }>;
    readonly name: string;
    readonly path: string;
    readonly revision: string;
  }>;
  readonly sharedStorageAddons: ReadonlyArray<{
    readonly installationId: string;
    readonly workerRevision: string;
  }>;
  readonly sharedStoragePresets: ReadonlyArray<{
    readonly accountLabel: string | null | undefined;
    readonly defaultName: string;
    readonly defaultNameTaken: boolean;
    readonly directoryExists: boolean;
    readonly id: string;
    readonly provider: SharedStorageProvider;
    readonly registeredName: string | null | undefined;
    readonly targetPath: string;
  }>;
};
export type SharedStorageQuery = {
  response: SharedStorageQuery$data;
  variables: SharedStorageQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "access",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "installationId",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "workerRevision",
  "storageKey": null
},
v3 = [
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
          (v0/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "identity",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "SharedStorageAddonGrant",
        "kind": "LinkedField",
        "name": "laneGrants",
        "plural": true,
        "selections": [
          (v1/*:: as any*/),
          (v2/*:: as any*/),
          (v0/*:: as any*/)
        ],
        "storageKey": null
      }
    ],
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "concreteType": "SharedStorageAddon",
    "kind": "LinkedField",
    "name": "sharedStorageAddons",
    "plural": true,
    "selections": [
      (v1/*:: as any*/),
      (v2/*:: as any*/)
    ],
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "concreteType": "SharedStoragePreset",
    "kind": "LinkedField",
    "name": "sharedStoragePresets",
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
        "name": "provider",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "accountLabel",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "defaultName",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "targetPath",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "directoryExists",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "registeredName",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "defaultNameTaken",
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
    "selections": (v3/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "SharedStorageQuery",
    "selections": (v3/*:: as any*/)
  },
  "params": {
    "cacheID": "e7a0cc3c90dd8e7babcd8c5f1683386c",
    "id": null,
    "metadata": {},
    "name": "SharedStorageQuery",
    "operationKind": "query",
    "text": "query SharedStorageQuery {\n  sharedStorage {\n    name\n    path\n    revision\n    directoryVerified\n    grants {\n      keeperName\n      access\n      identity\n    }\n    laneGrants {\n      installationId\n      workerRevision\n      access\n    }\n  }\n  sharedStorageAddons {\n    installationId\n    workerRevision\n  }\n  sharedStoragePresets {\n    id\n    provider\n    accountLabel\n    defaultName\n    targetPath\n    directoryExists\n    registeredName\n    defaultNameTaken\n  }\n}\n"
  }
};
})();

(node as any).hash = "db8705a5d54d02da22c17c2359adca33";

export default node;
