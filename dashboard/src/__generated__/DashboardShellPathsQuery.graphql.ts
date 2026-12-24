/**
 * @generated SignedSource<<6db593070332304f6432e14ecfc9dbf1>>
 * @relayHash 28c01f5b1dc3f6ef788704410b0e9404
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 468b83c1dd7d30277fd87502db2520eeb22958f7715b47e24bce4e1760976d48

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
    "args": null,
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
    "storageKey": null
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
    "cacheID": "28c01f5b1dc3f6ef788704410b0e9404",
    "id": "468b83c1dd7d30277fd87502db2520eeb22958f7715b47e24bce4e1760976d48",
    "metadata": {},
    "name": "DashboardShellPathsQuery",
    "operationKind": "query",
    "text": "query DashboardShellPathsQuery {\n  dashboardShell {\n    paths {\n      effectiveBasePath\n      effectiveMascRoot\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "4b1390cd366b302d1708f86e7f975f2b";

export default node;
