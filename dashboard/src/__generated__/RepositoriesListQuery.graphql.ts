/**
 * @generated SignedSource<<f52be4c7fda36356d9f67fc1b064a99d>>
 * @relayHash e464b6baab5ef52757f0541445f1d17e
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 4d0d2dca2220c5d5a30998be2dde07113be3b8fd33c8bf8b701c51fb9dabfdca

import { ConcreteRequest } from 'relay-runtime';
export type RepositoryStatus = "ACTIVE" | "CLONING" | "ERROR" | "PAUSED" | "%future added value";
export type RepositoriesListQuery$variables = Record<PropertyKey, never>;
export type RepositoriesListQuery$data = {
  readonly repositories: ReadonlyArray<{
    readonly autoSync: boolean;
    readonly codebase: string | null | undefined;
    readonly defaultBranch: string;
    readonly name: string;
    readonly repoId: string;
    readonly resolvedLocalPath: string;
    readonly status: RepositoryStatus;
    readonly syncInterval: number;
    readonly updatedAt: number;
    readonly url: string;
  }>;
};
export type RepositoriesListQuery = {
  response: RepositoriesListQuery$data;
  variables: RepositoriesListQuery$variables;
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
        "name": "url",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "codebase",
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
        "name": "defaultBranch",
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
    "name": "RepositoriesListQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "RepositoriesListQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "e464b6baab5ef52757f0541445f1d17e",
    "id": "4d0d2dca2220c5d5a30998be2dde07113be3b8fd33c8bf8b701c51fb9dabfdca",
    "metadata": {},
    "name": "RepositoriesListQuery",
    "operationKind": "query",
    "text": "query RepositoriesListQuery {\n  repositories {\n    repoId: id\n    name\n    url\n    codebase\n    resolvedLocalPath\n    defaultBranch\n    status\n    autoSync\n    syncInterval\n    updatedAt\n  }\n}\n"
  }
};
})();

(node as any).hash = "e06b06af894c0b4ee4b6fb65a783a2e9";

export default node;
