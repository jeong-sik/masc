/**
 * @generated SignedSource<<0fc2096d57f9504fffc8455fe846e767>>
 * @relayHash 813fb9b9e1b4b803945ae9ce2c375d7b
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID fb277fb704d7ae737aa2b5d5b0f74df457f1c47ff3c5ca3d67c6ef6dbedf573f

import { ConcreteRequest } from 'relay-runtime';
export type RepositoryStatus = "ACTIVE" | "CLONING" | "ERROR" | "PAUSED" | "%future added value";
export type ReposReadsRepositoriesQuery$variables = Record<PropertyKey, never>;
export type ReposReadsRepositoriesQuery$data = {
  readonly repositories: ReadonlyArray<{
    readonly autoSync: boolean;
    readonly errorMessage: string | null | undefined;
    readonly name: string;
    readonly repositoryId: string;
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
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "repositoryId",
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
    "cacheID": "813fb9b9e1b4b803945ae9ce2c375d7b",
    "id": "fb277fb704d7ae737aa2b5d5b0f74df457f1c47ff3c5ca3d67c6ef6dbedf573f",
    "metadata": {},
    "name": "ReposReadsRepositoriesQuery",
    "operationKind": "query",
    "text": "query ReposReadsRepositoriesQuery {\n  repositories {\n    repositoryId\n    name\n    resolvedLocalPath\n    status\n    errorMessage\n    autoSync\n    syncInterval\n    updatedAt\n  }\n}\n"
  }
};
})();

(node as any).hash = "3192511373de498b9c533f7e2a7d7851";

export default node;
