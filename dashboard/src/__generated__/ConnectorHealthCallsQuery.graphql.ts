/**
 * @generated SignedSource<<bd4017ac9bed59b74a9ea4e1d689d262>>
 * @relayHash fa5d2db314e710354e7de79c51a082c6
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID bdd4ac35dc6dc142769592115966063519b2d625c4e5be41e5bbc6e4f89fc17e

import { ConcreteRequest } from 'relay-runtime';
export type KeeperToolCallOutcome = "DEFERRED" | "FAILED" | "MALFORMED" | "SUCCEEDED" | "UNSETTLED" | "%future added value";
export type KeeperToolFailureClass = "DEPENDENCY_UNAVAILABLE" | "OPERATOR_CANCELLED" | "POLICY_REJECTION" | "RUNTIME_FAILURE" | "WORKFLOW_REJECTION" | "%future added value";
export type ConnectorHealthCallsQuery$variables = {
  keeper: string;
  limit: number;
};
export type ConnectorHealthCallsQuery$data = {
  readonly keeperToolCalls: {
    readonly calls: ReadonlyArray<{
      readonly definitionSource: string | null | undefined;
      readonly failureClass: KeeperToolFailureClass | null | undefined;
      readonly outcome: KeeperToolCallOutcome;
      readonly tool: string;
      readonly ts: number;
    }>;
    readonly health: string;
    readonly keeper: string;
  };
};
export type ConnectorHealthCallsQuery = {
  response: ConnectorHealthCallsQuery$data;
  variables: ConnectorHealthCallsQuery$variables;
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
    "name": "limit"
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
        "name": "limit",
        "variableName": "limit"
      }
    ],
    "concreteType": "KeeperToolCalls",
    "kind": "LinkedField",
    "name": "keeperToolCalls",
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
        "name": "health",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "KeeperToolCall",
        "kind": "LinkedField",
        "name": "calls",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "ts",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "tool",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "definitionSource",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "outcome",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "failureClass",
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
    "name": "ConnectorHealthCallsQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "ConnectorHealthCallsQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "fa5d2db314e710354e7de79c51a082c6",
    "id": "bdd4ac35dc6dc142769592115966063519b2d625c4e5be41e5bbc6e4f89fc17e",
    "metadata": {},
    "name": "ConnectorHealthCallsQuery",
    "operationKind": "query",
    "text": "query ConnectorHealthCallsQuery(\n  $keeper: String!\n  $limit: Int!\n) {\n  keeperToolCalls(keeper: $keeper, limit: $limit) {\n    keeper\n    health\n    calls {\n      ts\n      tool\n      definitionSource\n      outcome\n      failureClass\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "655513e2070a0976c1396d792fd42055";

export default node;
