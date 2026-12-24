/**
 * @generated SignedSource<<22901e8de1beab12cd3a8f20b688c86e>>
 * @relayHash ba3dbcc64db1287dea18e7fc0dd10534
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID f7e27a49400e1d2358a69f761c081bdc59ca01285bef2bc9b6c39c7ef1a78ed5

import { ConcreteRequest } from 'relay-runtime';
export type QueueContextOverlayShellQuery$variables = Record<PropertyKey, never>;
export type QueueContextOverlayShellQuery$data = {
  readonly dashboardShell: {
    readonly counts: {
      readonly agents: number;
      readonly keepers: number;
      readonly tasks: number | null | undefined;
    };
  };
};
export type QueueContextOverlayShellQuery = {
  response: QueueContextOverlayShellQuery$data;
  variables: QueueContextOverlayShellQuery$variables;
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
        "concreteType": "DashboardShellCounts",
        "kind": "LinkedField",
        "name": "counts",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "keepers",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "tasks",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "agents",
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
    "name": "QueueContextOverlayShellQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "QueueContextOverlayShellQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "ba3dbcc64db1287dea18e7fc0dd10534",
    "id": "f7e27a49400e1d2358a69f761c081bdc59ca01285bef2bc9b6c39c7ef1a78ed5",
    "metadata": {},
    "name": "QueueContextOverlayShellQuery",
    "operationKind": "query",
    "text": "query QueueContextOverlayShellQuery {\n  dashboardShell {\n    counts {\n      keepers\n      tasks\n      agents\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "fb8761c5e9e4ad4ba950e526bd64239b";

export default node;
