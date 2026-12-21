/**
 * @generated SignedSource<<f9668f292098ca147d128632d469d2dc>>
 * @relayHash 826f9e84f941be5eec61c75d640999a1
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 44b04c836025300597c0600a53b003a06acf92b7eaa45a0d628e991ef4b69869

import { ConcreteRequest } from 'relay-runtime';
export type KeeperForkView = "OUTSTANDING" | "RECENT" | "%future added value";
export type KeeperForksFleetRelayQuery$variables = {
  keeper?: string | null | undefined;
  limitPerKeeper?: number | null | undefined;
  view?: KeeperForkView | null | undefined;
};
export type KeeperForksFleetRelayQuery$data = {
  readonly keeperForksFleet: {
    readonly degradedKeepers: ReadonlyArray<string>;
    readonly keepers: ReadonlyArray<{
      readonly awaitingHandoff: number;
      readonly awaitingSnapshot: number;
      readonly firstWaitingAt: number | null | undefined;
      readonly heldDestinations: number;
      readonly journal: string;
      readonly keeper: string;
      readonly occupied: number;
      readonly rows: ReadonlyArray<{
        readonly claimCount: number;
        readonly createdAt: number;
        readonly forkId: string;
        readonly held: boolean;
        readonly installation: string | null | undefined;
        readonly joinedAt: number | null | undefined;
        readonly kind: string;
        readonly phase: string;
        readonly result: string | null | undefined;
        readonly sequence: string | null | undefined;
        readonly settledAt: number | null | undefined;
        readonly taskId: string | null | undefined;
        readonly ticket: string;
      }>;
      readonly totalOutstanding: number;
      readonly waiting: number;
    }>;
    readonly sampledAt: number;
    readonly totalAwaitingHandoff: number;
    readonly totalHeldDestinations: number;
    readonly totalOccupied: number;
    readonly totalWaiting: number;
  };
};
export type KeeperForksFleetRelayQuery = {
  response: KeeperForksFleetRelayQuery$data;
  variables: KeeperForksFleetRelayQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "keeper"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "limitPerKeeper"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "view"
},
v3 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "keeper",
        "variableName": "keeper"
      },
      {
        "kind": "Variable",
        "name": "limitPerKeeper",
        "variableName": "limitPerKeeper"
      },
      {
        "kind": "Variable",
        "name": "view",
        "variableName": "view"
      }
    ],
    "concreteType": "KeeperForksFleetSnapshot",
    "kind": "LinkedField",
    "name": "keeperForksFleet",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "sampledAt",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "totalOccupied",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "totalWaiting",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "totalAwaitingHandoff",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "totalHeldDestinations",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "KeeperForksKeeperSummary",
        "kind": "LinkedField",
        "name": "keepers",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "keeper",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "journal",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "occupied",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "waiting",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "awaitingSnapshot",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "awaitingHandoff",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "heldDestinations",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "totalOutstanding",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "firstWaitingAt",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "KeeperForkSummaryRow",
            "kind": "LinkedField",
            "name": "rows",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "forkId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "ticket",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "sequence",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "kind",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "phase",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "result",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "taskId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "installation",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "held",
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
                "name": "settledAt",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "joinedAt",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "claimCount",
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "degradedKeepers",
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
    "name": "KeeperForksFleetRelayQuery",
    "selections": (v3/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v0/*:: as any*/),
      (v2/*:: as any*/),
      (v1/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "KeeperForksFleetRelayQuery",
    "selections": (v3/*:: as any*/)
  },
  "params": {
    "cacheID": "826f9e84f941be5eec61c75d640999a1",
    "id": "44b04c836025300597c0600a53b003a06acf92b7eaa45a0d628e991ef4b69869",
    "metadata": {},
    "name": "KeeperForksFleetRelayQuery",
    "operationKind": "query",
    "text": "query KeeperForksFleetRelayQuery(\n  $keeper: String\n  $view: KeeperForkView\n  $limitPerKeeper: Int\n) {\n  keeperForksFleet(keeper: $keeper, view: $view, limitPerKeeper: $limitPerKeeper) {\n    sampledAt\n    totalOccupied\n    totalWaiting\n    totalAwaitingHandoff\n    totalHeldDestinations\n    keepers {\n      keeper\n      journal\n      occupied\n      waiting\n      awaitingSnapshot\n      awaitingHandoff\n      heldDestinations\n      totalOutstanding\n      firstWaitingAt\n      rows {\n        forkId\n        ticket\n        sequence\n        kind\n        phase\n        result\n        taskId\n        installation\n        held\n        createdAt\n        settledAt\n        joinedAt\n        claimCount\n      }\n    }\n    degradedKeepers\n  }\n}\n"
  }
};
})();

(node as any).hash = "f3275a43c77316264cdc5b31720aee2b";

export default node;
