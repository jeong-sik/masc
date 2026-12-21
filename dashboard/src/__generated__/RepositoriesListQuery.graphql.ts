/**
 * @generated SignedSource<<adcfdd111ba99610e3f8b89052bfd0b3>>
 * @relayHash 39809293d2c6365874db43f9a683005d
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID f11f86a305607e7bd83ddb5afde8d2ebcd371ed1e8f54ed4ba2d77a978333c61

import { ConcreteRequest } from 'relay-runtime';
export type RepositoryStatus = "ACTIVE" | "CLONING" | "ERROR" | "PAUSED" | "%future added value";
export type RepositoriesListQuery$variables = Record<PropertyKey, never>;
export type RepositoriesListQuery$data = {
  readonly repositories: ReadonlyArray<{
    readonly autoSync: boolean;
    readonly codebase: string | null | undefined;
    readonly defaultBranch: string;
    readonly name: string;
    readonly repositoryId: string;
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
    "cacheID": "39809293d2c6365874db43f9a683005d",
    "id": "f11f86a305607e7bd83ddb5afde8d2ebcd371ed1e8f54ed4ba2d77a978333c61",
    "metadata": {},
    "name": "RepositoriesListQuery",
    "operationKind": "query",
    "text": "query RepositoriesListQuery {\n  repositories {\n    repositoryId\n    name\n    url\n    codebase\n    resolvedLocalPath\n    defaultBranch\n    status\n    autoSync\n    syncInterval\n    updatedAt\n  }\n}\n"
  }
};
})();

(node as any).hash = "32d1a11f6aa3caf5f517a52ca2528870";

export default node;
