/**
 * @generated SignedSource<<ada46d5050c8977d935d496f846c62c5>>
 * @relayHash a91b7f99629ae9ff8a16796ae3777c8d
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 2a0411d06d0d52cc4f746c088a81849664bad5f91ea3431218adb820f4f4f934

import { ConcreteRequest } from 'relay-runtime';
export type RepositoryStatus = "ACTIVE" | "CLONING" | "ERROR" | "PAUSED" | "%future added value";
export type ReposReadsRepositoriesQuery$variables = Record<PropertyKey, never>;
export type ReposReadsRepositoriesQuery$data = {
  readonly repositories: ReadonlyArray<{
    readonly autoSync: boolean;
    readonly errorMessage: string | null | undefined;
    readonly name: string;
    readonly repoId: string;
    readonly resolvedLocalPath: string;
    readonly status: RepositoryStatus;
    readonly syncInterval: number;
    readonly updatedAt: number;
  }>;
};
export type ReposReadsRepositoriesQuery = {
  response: ReposReadsRepositoriesQuery$data;
  variables: ReposReadsRepositoriesQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "Repository",
    "kind": "LinkedField",
    "name": "repositories",
    "plural": true,
    "selections": [
      {
        "alias": "repoId",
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
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "resolvedLocalPath",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "status",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "errorMessage",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "autoSync",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "syncInterval",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "updatedAt",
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
    "name": "ReposReadsRepositoriesQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "ReposReadsRepositoriesQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "a91b7f99629ae9ff8a16796ae3777c8d",
    "id": "2a0411d06d0d52cc4f746c088a81849664bad5f91ea3431218adb820f4f4f934",
    "metadata": {},
    "name": "ReposReadsRepositoriesQuery",
    "operationKind": "query",
    "text": "query ReposReadsRepositoriesQuery {\n  repositories {\n    repoId: id\n    name\n    resolvedLocalPath\n    status\n    errorMessage\n    autoSync\n    syncInterval\n    updatedAt\n  }\n}\n"
  }
};
})();

(node as any).hash = "dc8e824bbc5eba1c0bdfd833f3ef3c21";

export default node;
