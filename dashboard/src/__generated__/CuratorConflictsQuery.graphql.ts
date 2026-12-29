/**
 * @generated SignedSource<<34bb6669665c70f34f7cd2f2434bd376>>
 * @relayHash 79f161031f8dbe0ba1d0820bcfda1e22
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 1d4e788d0b8dfe863109e96aa6c3aa8e8945e1f7f8349896788b3229d6c5df28

import { ConcreteRequest } from 'relay-runtime';
export type WorkspaceMemoryLedgerSourceState = "ABSENT" | "PRESENT" | "UNAVAILABLE" | "%future added value";
export type WorkspaceMemoryLedgerStatus = "AVAILABLE" | "MISSING" | "%future added value";
export type CuratorConflictsQuery$variables = Record<PropertyKey, never>;
export type CuratorConflictsQuery$data = {
  readonly workspaceMemoryLedger: {
    readonly conflicts: ReadonlyArray<{
      readonly id: string;
      readonly members: ReadonlyArray<{
        readonly currentClaim: string | null | undefined;
        readonly sourceState: WorkspaceMemoryLedgerSourceState;
      }>;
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
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "WorkspaceMemoryLedgerFact",
            "kind": "LinkedField",
            "name": "members",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "sourceState",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "currentClaim",
                "storageKey": null
              }
            ],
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
    "cacheID": "79f161031f8dbe0ba1d0820bcfda1e22",
    "id": "1d4e788d0b8dfe863109e96aa6c3aa8e8945e1f7f8349896788b3229d6c5df28",
    "metadata": {},
    "name": "CuratorConflictsQuery",
    "operationKind": "query",
    "text": "query CuratorConflictsQuery {\n  workspaceMemoryLedger {\n    status\n    conflicts {\n      id\n      text\n      members {\n        sourceState\n        currentClaim\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "5d45817f48b3ebcb2f1b3f5086352ce4";

export default node;
