/**
 * @generated SignedSource<<c98d0c2e13a7a69505cd97e823d1a5a9>>
 * @relayHash a0072a4bd04b0a7e1cce18bf7d389465
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID ba9cfe4d7701667fd070f4803559202f9506eb6cf51760814d8242f3e31143ce

import { ConcreteRequest } from 'relay-runtime';
export type KeeperTurnRecordRelayQuery$variables = {
  keeper: string;
  turnRef: string;
};
export type KeeperTurnRecordRelayQuery$data = {
  readonly keeperTurnDiagnostics: {
    readonly keeper: string;
    readonly turnRecord: {
      readonly __typename: "KeeperTurnRecordDiagnosticReady";
      readonly recordJson: string;
      readonly skippedRows: number;
    } | {
      readonly __typename: "KeeperTurnRecordNotFound";
      readonly notFoundDetail: string;
    } | {
      readonly __typename: "KeeperTurnRecordUnavailable";
      readonly unavailableDetail: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
    readonly turnRef: string;
  };
};
export type KeeperTurnRecordRelayQuery = {
  response: KeeperTurnRecordRelayQuery$data;
  variables: KeeperTurnRecordRelayQuery$variables;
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
    "name": "turnRef"
  }
],
v1 = [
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
        "name": "turnRef",
        "variableName": "turnRef"
      }
    ],
    "concreteType": "KeeperTurnDiagnostics",
    "kind": "LinkedField",
    "name": "keeperTurnDiagnostics",
    "plural": false,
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
        "name": "turnRef",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "turnRecord",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "__typename",
            "storageKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "skippedRows",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "recordJson",
                "storageKey": null
              }
            ],
            "type": "KeeperTurnRecordDiagnosticReady",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "notFoundDetail",
                "storageKey": null
              }
            ],
            "type": "KeeperTurnRecordNotFound",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "unavailableDetail",
                "storageKey": null
              }
            ],
            "type": "KeeperTurnRecordUnavailable",
            "abstractKey": null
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
    "name": "KeeperTurnRecordRelayQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "KeeperTurnRecordRelayQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "a0072a4bd04b0a7e1cce18bf7d389465",
    "id": "ba9cfe4d7701667fd070f4803559202f9506eb6cf51760814d8242f3e31143ce",
    "metadata": {},
    "name": "KeeperTurnRecordRelayQuery",
    "operationKind": "query",
    "text": "query KeeperTurnRecordRelayQuery(\n  $keeper: String!\n  $turnRef: String!\n) {\n  keeperTurnDiagnostics(keeper: $keeper, turnRef: $turnRef) {\n    keeper\n    turnRef\n    turnRecord {\n      __typename\n      ... on KeeperTurnRecordDiagnosticReady {\n        skippedRows\n        recordJson\n      }\n      ... on KeeperTurnRecordNotFound {\n        notFoundDetail\n      }\n      ... on KeeperTurnRecordUnavailable {\n        unavailableDetail\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "6f0c6756ecef627db5f6c68902c8464b";

export default node;
