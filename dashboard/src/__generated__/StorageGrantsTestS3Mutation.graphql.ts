/**
 * @generated SignedSource<<87652d7c446ffdc7559e01888ac47c4c>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type SharedStorageS3ProbeOutcome = "AUTH_FAILED" | "BUCKET_NOT_FOUND" | "CONNECTION_FAILED" | "CREDENTIALS_UNAVAILABLE" | "ENDPOINT_REFUSED" | "NOT_FOUND" | "NOT_S3" | "REACHABLE" | "%future added value";
export type StorageGrantsTestS3Mutation$variables = {
  storage: string;
};
export type StorageGrantsTestS3Mutation$data = {
  readonly testSharedStorageS3: {
    readonly detail: string | null | undefined;
    readonly outcome: SharedStorageS3ProbeOutcome;
  };
};
export type StorageGrantsTestS3Mutation = {
  response: StorageGrantsTestS3Mutation$data;
  variables: StorageGrantsTestS3Mutation$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "storage"
  }
],
v1 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "storage",
        "variableName": "storage"
      }
    ],
    "concreteType": "SharedStorageS3ProbeResult",
    "kind": "LinkedField",
    "name": "testSharedStorageS3",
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
    "name": "StorageGrantsTestS3Mutation",
    "selections": (v1/*:: as any*/),
    "type": "Mutation",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "StorageGrantsTestS3Mutation",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "3d61eb637aa1851c4628f38811934db7",
    "id": null,
    "metadata": {},
    "name": "StorageGrantsTestS3Mutation",
    "operationKind": "mutation",
    "text": "mutation StorageGrantsTestS3Mutation(\n  $storage: String!\n) {\n  testSharedStorageS3(storage: $storage) {\n    outcome\n    detail\n  }\n}\n"
  }
};
})();

(node as any).hash = "daef542a9955d370359b649e08e45965";

export default node;
