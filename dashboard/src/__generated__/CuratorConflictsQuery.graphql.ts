/**
 * @generated SignedSource<<c18bb0124161b8ee1ae262c11236b76e>>
 * @relayHash b8ec031481890c566eee42002e1c5adf
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID ae6de88265087d90882b272d6692c0a197e301dfb056a8dc511cb7405d8183ee

import { ConcreteRequest } from 'relay-runtime';
export type WorkspaceMemoryLedgerStatus = "AVAILABLE" | "MISSING" | "%future added value";
export type CuratorConflictsQuery$variables = Record<PropertyKey, never>;
export type CuratorConflictsQuery$data = {
  readonly workspaceMemoryLedger: {
    readonly conflicts: ReadonlyArray<{
      readonly id: string;
      readonly text: string;
    }>;
    readonly status: WorkspaceMemoryLedgerStatus;
  };
};
export type CuratorConflictsQuery = {
  response: CuratorConflictsQuery$data;
  variables: CuratorConflictsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "WorkspaceMemoryLedger",
    "kind": "LinkedField",
    "name": "workspaceMemoryLedger",
    "plural": false,
    "selections": [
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
        "concreteType": "WorkspaceMemoryLedgerEntry",
        "kind": "LinkedField",
        "name": "conflicts",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "id",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "text",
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
    "name": "CuratorConflictsQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "CuratorConflictsQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "b8ec031481890c566eee42002e1c5adf",
    "id": "ae6de88265087d90882b272d6692c0a197e301dfb056a8dc511cb7405d8183ee",
    "metadata": {},
    "name": "CuratorConflictsQuery",
    "operationKind": "query",
    "text": "query CuratorConflictsQuery {\n  workspaceMemoryLedger {\n    status\n    conflicts {\n      id\n      text\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "33dff6337b55a5dcfd8736c37d3c934f";

export default node;
