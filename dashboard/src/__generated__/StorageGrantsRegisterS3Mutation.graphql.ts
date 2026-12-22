/**
 * @generated SignedSource<<fc9fcec13e8d0872103e78aab524d7cb>>
 * @relayHash 6888f18ace1130b367597d011a8de65e
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 0ba3263b44bdfcf9def38700fe70411edd730a462df3e0b77fa963ae50d532ed

import { ConcreteRequest } from 'relay-runtime';
export type SharedStorageS3ConnectOutcome = "ALREADY_REGISTERED" | "AUTH_FAILED" | "BUCKET_NOT_FOUND" | "CONNECTED" | "CONNECTION_FAILED" | "ENDPOINT_REFUSED" | "INVALID_CONFIG" | "INVALID_NAME" | "UNCONFIRMED" | "%future added value";
export type SharedStorageS3Provider = "AWS_S3" | "CLOUDFLARE_R2" | "S3_COMPATIBLE" | "%future added value";
export type StorageGrantsRegisterS3Mutation$variables = {
  accessKeyId: string;
  bucket: string;
  endpoint: string;
  name: string;
  pathStyle?: boolean | null | undefined;
  prefix?: string | null | undefined;
  provider: SharedStorageS3Provider;
  region: string;
  secretAccessKey: string;
};
export type StorageGrantsRegisterS3Mutation$data = {
  readonly registerSharedStorageS3: {
    readonly detail: string | null | undefined;
    readonly outcome: SharedStorageS3ConnectOutcome;
  };
};
export type StorageGrantsRegisterS3Mutation = {
  response: StorageGrantsRegisterS3Mutation$data;
  variables: StorageGrantsRegisterS3Mutation$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "accessKeyId"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "bucket"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "endpoint"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "name"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "pathStyle"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "prefix"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "provider"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "region"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "secretAccessKey"
  }
],
v1 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "accessKeyId",
        "variableName": "accessKeyId"
      },
      {
        "kind": "Variable",
        "name": "bucket",
        "variableName": "bucket"
      },
      {
        "kind": "Variable",
        "name": "endpoint",
        "variableName": "endpoint"
      },
      {
        "kind": "Variable",
        "name": "name",
        "variableName": "name"
      },
      {
        "kind": "Variable",
        "name": "pathStyle",
        "variableName": "pathStyle"
      },
      {
        "kind": "Variable",
        "name": "prefix",
        "variableName": "prefix"
      },
      {
        "kind": "Variable",
        "name": "provider",
        "variableName": "provider"
      },
      {
        "kind": "Variable",
        "name": "region",
        "variableName": "region"
      },
      {
        "kind": "Variable",
        "name": "secretAccessKey",
        "variableName": "secretAccessKey"
      }
    ],
    "concreteType": "SharedStorageS3ConnectResult",
    "kind": "LinkedField",
    "name": "registerSharedStorageS3",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "outcome",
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
];
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "StorageGrantsRegisterS3Mutation",
    "selections": (v1/*:: as any*/),
    "type": "Mutation",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "StorageGrantsRegisterS3Mutation",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "6888f18ace1130b367597d011a8de65e",
    "id": "0ba3263b44bdfcf9def38700fe70411edd730a462df3e0b77fa963ae50d532ed",
    "metadata": {},
    "name": "StorageGrantsRegisterS3Mutation",
    "operationKind": "mutation",
    "text": "mutation StorageGrantsRegisterS3Mutation(\n  $accessKeyId: String!\n  $bucket: String!\n  $endpoint: String!\n  $name: String!\n  $pathStyle: Boolean\n  $prefix: String\n  $provider: SharedStorageS3Provider!\n  $region: String!\n  $secretAccessKey: String!\n) {\n  registerSharedStorageS3(accessKeyId: $accessKeyId, bucket: $bucket, endpoint: $endpoint, name: $name, pathStyle: $pathStyle, prefix: $prefix, provider: $provider, region: $region, secretAccessKey: $secretAccessKey) {\n    outcome\n    detail\n  }\n}\n"
  }
};
})();

(node as any).hash = "09bc6592e3bff447abc77521aa67de5d";

export default node;
