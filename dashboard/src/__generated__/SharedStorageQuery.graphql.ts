/**
 * @generated SignedSource<<1da8e725cc6460f62988ff4e4a75875c>>
 * @relayHash 2e524842d303d5f6ec6e95dbb38bed18
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID ad77d530688e9d21eb4b87c408cbca33fce02f52a8d64b1896bfcc4e521c0a47

import { ConcreteRequest } from 'relay-runtime';
export type SharedStorageAccess = "READ" | "READ_WRITE" | "%future added value";
export type SharedStorageBackend = "LOCAL" | "S3" | "%future added value";
export type SharedStorageIdentity = "CURRENT" | "REPLACED" | "UNVERIFIED" | "%future added value";
export type SharedStorageProvider = "DROPBOX" | "EXTERNAL_DRIVE" | "GOOGLE_DRIVE" | "ICLOUD" | "LOCAL" | "ONEDRIVE" | "%future added value";
export type SharedStorageS3Provider = "AWS_S3" | "CLOUDFLARE_R2" | "S3_COMPATIBLE" | "%future added value";
export type SharedStorageVolumeLevel = "CRITICAL" | "LOW" | "ROOMY" | "%future added value";
export type SharedStorageQuery$variables = Record<PropertyKey, never>;
export type SharedStorageQuery$data = {
  readonly sharedStorage: ReadonlyArray<{
    readonly backend: SharedStorageBackend;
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
    readonly s3: {
      readonly accessKeyHint: string;
      readonly bucket: string;
      readonly endpoint: string;
      readonly pathStyle: boolean;
      readonly prefix: string | null | undefined;
      readonly provider: SharedStorageS3Provider;
      readonly region: string;
    } | null | undefined;
    readonly volume: {
      readonly availableBytes: string;
      readonly level: SharedStorageVolumeLevel;
      readonly sharesWorkspaceDisk: boolean | null | undefined;
      readonly totalBytes: string;
      readonly usedPercent: number;
    } | null | undefined;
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
    readonly presetId: string;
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
  "name": "provider",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "access",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "installationId",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "workerRevision",
  "storageKey": null
},
v4 = [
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
        "name": "backend",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "SharedStorageS3Info",
        "kind": "LinkedField",
        "name": "s3",
        "plural": false,
        "selections": [
          (v0/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "endpoint",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "region",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "bucket",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "prefix",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "pathStyle",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "accessKeyHint",
            "storageKey": null
          }
        ],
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
          (v1/*:: as any*/),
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
          (v2/*:: as any*/),
          (v3/*:: as any*/),
          (v1/*:: as any*/)
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "SharedStorageVolume",
        "kind": "LinkedField",
        "name": "volume",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "totalBytes",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "availableBytes",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "usedPercent",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "level",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "sharesWorkspaceDisk",
            "storageKey": null
          }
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
      (v2/*:: as any*/),
      (v3/*:: as any*/)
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
        "alias": "presetId",
        "args": null,
        "kind": "ScalarField",
        "name": "id",
        "storageKey": null
      },
      (v0/*:: as any*/),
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
    "selections": (v4/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "SharedStorageQuery",
    "selections": (v4/*:: as any*/)
  },
  "params": {
    "cacheID": "2e524842d303d5f6ec6e95dbb38bed18",
    "id": "ad77d530688e9d21eb4b87c408cbca33fce02f52a8d64b1896bfcc4e521c0a47",
    "metadata": {},
    "name": "SharedStorageQuery",
    "operationKind": "query",
    "text": "query SharedStorageQuery {\n  sharedStorage {\n    name\n    path\n    backend\n    s3 {\n      provider\n      endpoint\n      region\n      bucket\n      prefix\n      pathStyle\n      accessKeyHint\n    }\n    revision\n    directoryVerified\n    grants {\n      keeperName\n      access\n      identity\n    }\n    laneGrants {\n      installationId\n      workerRevision\n      access\n    }\n    volume {\n      totalBytes\n      availableBytes\n      usedPercent\n      level\n      sharesWorkspaceDisk\n    }\n  }\n  sharedStorageAddons {\n    installationId\n    workerRevision\n  }\n  sharedStoragePresets {\n    presetId: id\n    provider\n    accountLabel\n    defaultName\n    targetPath\n    directoryExists\n    registeredName\n    defaultNameTaken\n  }\n}\n"
  }
};
})();

(node as any).hash = "3d5ef8629cb7965197e17a63597bf0f0";

export default node;
