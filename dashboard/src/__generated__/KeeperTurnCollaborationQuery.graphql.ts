/**
 * @generated SignedSource<<478aac86e79e80fba7e6c0ba9776e625>>
 * @relayHash b3ca1ae620e9302da6579a82bd6f1043
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID f5bc5f6797c8b848eb1afee73d08c32c0000c85ddb1d6b4965c1ea9dd3e74bec

import { ConcreteRequest } from 'relay-runtime';
export type KeeperTurnCollaborationRelation = "DISPATCHED" | "RECEIVED" | "%future added value";
export type KeeperTurnCollaborationState = "CANCELLED" | "FAILED" | "QUEUED" | "RUNNING" | "SUCCEEDED" | "UNKNOWN" | "%future added value";
export type KeeperTurnCollaborationQuery$variables = {
  followApproval: boolean;
  keeper: string;
  turn: string;
};
export type KeeperTurnCollaborationQuery$data = {
  readonly keeperTurnCollaboration: {
    readonly approvalHandoff?: {
      readonly pending: boolean;
      readonly turns: ReadonlyArray<{
        readonly closedAt: number;
        readonly openedAt: number;
        readonly turnRef: string;
      }>;
    } | null | undefined;
    readonly branches: ReadonlyArray<{
      readonly createdAt: number | null | undefined;
      readonly execution: {
        readonly closedAt: number;
        readonly openedAt: number;
        readonly turnRef: string;
      } | null | undefined;
      readonly operationRef: string;
      readonly peer: string;
      readonly relation: KeeperTurnCollaborationRelation;
      readonly returns: ReadonlyArray<{
        readonly closedAt: number;
        readonly openedAt: number;
        readonly turnRef: string;
      }>;
      readonly settledAt: number | null | undefined;
      readonly startedAt: number | null | undefined;
      readonly state: KeeperTurnCollaborationState;
    }>;
    readonly partial: boolean;
  } | null | undefined;
};
export type KeeperTurnCollaborationQuery = {
  response: KeeperTurnCollaborationQuery$data;
  variables: KeeperTurnCollaborationQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "followApproval"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "keeper"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "turn"
},
v3 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "turnRef",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "openedAt",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "closedAt",
    "storageKey": null
  }
],
v4 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "keeperName",
        "variableName": "keeper"
      },
      {
        "kind": "Variable",
        "name": "turnRef",
        "variableName": "turn"
      }
    ],
    "concreteType": "KeeperTurnCollaboration",
    "kind": "LinkedField",
    "name": "keeperTurnCollaboration",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "partial",
        "storageKey": null
      },
      {
        "condition": "followApproval",
        "kind": "Condition",
        "passingValue": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "concreteType": "KeeperTurnApprovalHandoff",
            "kind": "LinkedField",
            "name": "approvalHandoff",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "pending",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "KeeperTurnCollaborationExecution",
                "kind": "LinkedField",
                "name": "turns",
                "plural": true,
                "selections": (v3/*:: as any*/),
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ]
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "KeeperTurnCollaborationBranch",
        "kind": "LinkedField",
        "name": "branches",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "relation",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "peer",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "operationRef",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "state",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "createdAt",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "startedAt",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "settledAt",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "KeeperTurnCollaborationExecution",
            "kind": "LinkedField",
            "name": "execution",
            "plural": false,
            "selections": (v3/*:: as any*/),
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "KeeperTurnCollaborationExecution",
            "kind": "LinkedField",
            "name": "returns",
            "plural": true,
            "selections": (v3/*:: as any*/),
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
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "KeeperTurnCollaborationQuery",
    "selections": (v4/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v1/*:: as any*/),
      (v2/*:: as any*/),
      (v0/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "KeeperTurnCollaborationQuery",
    "selections": (v4/*:: as any*/)
  },
  "params": {
    "cacheID": "b3ca1ae620e9302da6579a82bd6f1043",
    "id": "f5bc5f6797c8b848eb1afee73d08c32c0000c85ddb1d6b4965c1ea9dd3e74bec",
    "metadata": {},
    "name": "KeeperTurnCollaborationQuery",
    "operationKind": "query",
    "text": "query KeeperTurnCollaborationQuery(\n  $keeper: String!\n  $turn: String!\n  $followApproval: Boolean!\n) {\n  keeperTurnCollaboration(keeperName: $keeper, turnRef: $turn) {\n    partial\n    approvalHandoff @include(if: $followApproval) {\n      pending\n      turns {\n        turnRef\n        openedAt\n        closedAt\n      }\n    }\n    branches {\n      relation\n      peer\n      operationRef\n      state\n      createdAt\n      startedAt\n      settledAt\n      execution {\n        turnRef\n        openedAt\n        closedAt\n      }\n      returns {\n        turnRef\n        openedAt\n        closedAt\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "0e8dfeee5a5e5ff86e1424b8fbb9126f";

export default node;
