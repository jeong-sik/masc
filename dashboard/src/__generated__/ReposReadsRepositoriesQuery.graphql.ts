/**
 * @generated SignedSource<<ed4cfc7205d80749eee4721e8f62e549>>
 * @relayHash b67a276d2159aee2e25906b2708ff389
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 2847af52202e810edbf0c2ecb1370ec90081d0694d49aa69d6614be3de6a3763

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
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "repositoryId",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "name",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "resolvedLocalPath",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "status",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "errorMessage",
  "storageKey": null
},
v5 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "autoSync",
  "storageKey": null
},
v6 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "syncInterval",
  "storageKey": null
},
v7 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "updatedAt",
  "storageKey": null
};
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "ReposReadsRepositoriesQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "Repository",
        "kind": "LinkedField",
        "name": "repositories",
        "plural": true,
        "selections": [
          (v0/*:: as any*/),
          (v1/*:: as any*/),
          (v2/*:: as any*/),
          (v3/*:: as any*/),
          (v4/*:: as any*/),
          (v5/*:: as any*/),
          (v6/*:: as any*/),
          (v7/*:: as any*/)
        ],
        "storageKey": null
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "ReposReadsRepositoriesQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "Repository",
        "kind": "LinkedField",
        "name": "repositories",
        "plural": true,
        "selections": [
          (v0/*:: as any*/),
          (v1/*:: as any*/),
          (v2/*:: as any*/),
          (v3/*:: as any*/),
          (v4/*:: as any*/),
          (v5/*:: as any*/),
          (v6/*:: as any*/),
          (v7/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "id",
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "b67a276d2159aee2e25906b2708ff389",
    "id": "2847af52202e810edbf0c2ecb1370ec90081d0694d49aa69d6614be3de6a3763",
    "metadata": {},
    "name": "ReposReadsRepositoriesQuery",
    "operationKind": "query",
    "text": "query ReposReadsRepositoriesQuery {\n  repositories {\n    repositoryId\n    name\n    resolvedLocalPath\n    status\n    errorMessage\n    autoSync\n    syncInterval\n    updatedAt\n    id\n  }\n}\n"
  }
};
})();

(node as any).hash = "3192511373de498b9c533f7e2a7d7851";

export default node;
