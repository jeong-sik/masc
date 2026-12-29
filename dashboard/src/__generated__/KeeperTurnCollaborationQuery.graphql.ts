/**
 * @generated SignedSource<<fb3746f902aede840625a624f9e79f2c>>
 * @relayHash 59e505ceffb43501015e9d86eed713c9
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 11be887c74b582e6f5dbea276cef3f939378eb02e942966fc025a96001f99ec9

import { ConcreteRequest } from 'relay-runtime';
export type KeeperTurnCollaborationRelation = "DISPATCHED" | "RECEIVED" | "%future added value";
export type KeeperTurnCollaborationState = "CANCELLED" | "FAILED" | "QUEUED" | "RUNNING" | "SUCCEEDED" | "UNKNOWN" | "%future added value";
export type KeeperTurnCollaborationQuery$variables = {
  keeper: string;
  turn: string;
};
export type KeeperTurnCollaborationQuery$data = {
  readonly keeperTurnCollaboration: {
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
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "keeper"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "turn"
  }
],
v1 = [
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
v2 = [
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
            "selections": (v1/*:: as any*/),
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "KeeperTurnCollaborationExecution",
            "kind": "LinkedField",
            "name": "returns",
            "plural": true,
            "selections": (v1/*:: as any*/),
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
    "name": "KeeperTurnCollaborationQuery",
    "selections": (v2/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "KeeperTurnCollaborationQuery",
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "cacheID": "59e505ceffb43501015e9d86eed713c9",
    "id": "11be887c74b582e6f5dbea276cef3f939378eb02e942966fc025a96001f99ec9",
    "metadata": {},
    "name": "KeeperTurnCollaborationQuery",
    "operationKind": "query",
    "text": "query KeeperTurnCollaborationQuery(\n  $keeper: String!\n  $turn: String!\n) {\n  keeperTurnCollaboration(keeperName: $keeper, turnRef: $turn) {\n    partial\n    branches {\n      relation\n      peer\n      operationRef\n      state\n      createdAt\n      startedAt\n      settledAt\n      execution {\n        turnRef\n        openedAt\n        closedAt\n      }\n      returns {\n        turnRef\n        openedAt\n        closedAt\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "292e6022bc611714e108adf4c7857dbe";

export default node;
