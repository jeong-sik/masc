/**
 * @generated SignedSource<<675854cc12e04c303e434acae2e598b4>>
 * @relayHash 54a941e98ee39848f92468098a187d2b
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID f0c3e049356e063cbac61c112900502cc4d5bf851a197e6fe43c3dfcf6db2067

import { ConcreteRequest } from 'relay-runtime';
export type WorkspaceMemoryLedgerDispositionKind = "CLAIM" | "CONFLICT" | "EXCLUDED" | "%future added value";
export type WorkspaceMemoryLedgerSourceState = "ABSENT" | "PRESENT" | "UNAVAILABLE" | "%future added value";
export type WorkspaceMemoryLedgerStatus = "AVAILABLE" | "MISSING" | "%future added value";
export type WorldProposalQuery$variables = {
  factId: string;
  revision: number;
};
export type WorldProposalQuery$data = {
  readonly workspaceMemoryLedger: {
    readonly status: WorkspaceMemoryLedgerStatus;
    readonly worldProposal: {
      readonly commonClaim: string | null | undefined;
      readonly factId: string;
      readonly proposers: ReadonlyArray<{
        readonly complete: boolean;
        readonly keeperId: string;
        readonly members: ReadonlyArray<{
          readonly currentClaim: string | null | undefined;
          readonly disposition: {
            readonly kind: WorkspaceMemoryLedgerDispositionKind;
          };
          readonly sourceState: WorkspaceMemoryLedgerSourceState;
        }>;
      }>;
      readonly revision: number;
    } | null | undefined;
  };
};
export type WorldProposalQuery = {
  response: WorldProposalQuery$data;
  variables: WorldProposalQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "factId"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "revision"
  }
],
v1 = [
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
        "args": [
          {
            "kind": "Variable",
            "name": "factId",
            "variableName": "factId"
          },
          {
            "kind": "Variable",
            "name": "revision",
            "variableName": "revision"
          }
        ],
        "concreteType": "WorldMemoryProposal",
        "kind": "LinkedField",
        "name": "worldProposal",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "factId",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "revision",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "commonClaim",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "WorldMemoryProposer",
            "kind": "LinkedField",
            "name": "proposers",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "keeperId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "complete",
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
                    "concreteType": "WorkspaceMemoryLedgerDisposition",
                    "kind": "LinkedField",
                    "name": "disposition",
                    "plural": false,
                    "selections": [
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "kind",
                        "storageKey": null
                      }
                    ],
                    "storageKey": null
                  },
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
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "WorldProposalQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "WorldProposalQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "54a941e98ee39848f92468098a187d2b",
    "id": "f0c3e049356e063cbac61c112900502cc4d5bf851a197e6fe43c3dfcf6db2067",
    "metadata": {},
    "name": "WorldProposalQuery",
    "operationKind": "query",
    "text": "query WorldProposalQuery(\n  $factId: String!\n  $revision: Int!\n) {\n  workspaceMemoryLedger {\n    status\n    worldProposal(factId: $factId, revision: $revision) {\n      factId\n      revision\n      commonClaim\n      proposers {\n        keeperId\n        complete\n        members {\n          disposition {\n            kind\n          }\n          sourceState\n          currentClaim\n        }\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "575172c6c068e5f300bc6ce2b3e67cbc";

export default node;
