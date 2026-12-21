/**
 * @generated SignedSource<<08738f35ddfa64060bad0edc4a8caf91>>
 * @relayHash e3c37bdb2d9382ab6a2009bdbdd43da1
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 90ecefc999f9aede66a78990dd0ecbdbefd72130f5f5a81e0231cfaab5ab9893

import { ConcreteRequest } from 'relay-runtime';
export type DashboardShellPathsQuery$variables = Record<PropertyKey, never>;
export type DashboardShellPathsQuery$data = {
  readonly dashboardShell: {
    readonly paths: {
      readonly effectiveBasePath: string;
      readonly effectiveMascRoot: string;
    };
  };
};
export type DashboardShellPathsQuery = {
  response: DashboardShellPathsQuery$data;
  variables: DashboardShellPathsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Literal",
        "name": "light",
        "value": true
      }
    ],
    "concreteType": "DashboardShell",
    "kind": "LinkedField",
    "name": "dashboardShell",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "DashboardShellPaths",
        "kind": "LinkedField",
        "name": "paths",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "effectiveBasePath",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "effectiveMascRoot",
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ],
    "storageKey": "dashboardShell(light:true)"
  }
];
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "DashboardShellPathsQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "DashboardShellPathsQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "e3c37bdb2d9382ab6a2009bdbdd43da1",
    "id": "90ecefc999f9aede66a78990dd0ecbdbefd72130f5f5a81e0231cfaab5ab9893",
    "metadata": {},
    "name": "DashboardShellPathsQuery",
    "operationKind": "query",
    "text": "query DashboardShellPathsQuery {\n  dashboardShell(light: true) {\n    paths {\n      effectiveBasePath\n      effectiveMascRoot\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "c65d214a452c8a34a4ea3e48386f3007";

export default node;
