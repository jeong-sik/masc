/**
 * @generated SignedSource<<acbafb8f086496a8273b3b0633bf638d>>
 * @relayHash 7b8818fc31b60d245d4e771210eda304
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 9773511ecf008beffd18cc9d34945a5a8189ac2c5408ebe70eb1139df4edeb81

import { ConcreteRequest } from 'relay-runtime';
export type QuotasTabKeeperGatewaySpendQuery$variables = {
  days: number;
};
export type QuotasTabKeeperGatewaySpendQuery$data = {
  readonly keeperGatewaySpend: {
    readonly daysWithRows: number;
    readonly firstDay: string;
    readonly lastDay: string;
    readonly rows: ReadonlyArray<{
      readonly allowanceUsd: number;
      readonly billingSource: string | null | undefined;
      readonly keeperName: string;
      readonly requests: number;
      readonly requestsWithAllowance: number;
    }>;
  };
};
export type QuotasTabKeeperGatewaySpendQuery = {
  response: QuotasTabKeeperGatewaySpendQuery$data;
  variables: QuotasTabKeeperGatewaySpendQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "days"
  }
],
v1 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "days",
        "variableName": "days"
      }
    ],
    "concreteType": "KeeperGatewaySpendWindow",
    "kind": "LinkedField",
    "name": "keeperGatewaySpend",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "firstDay",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "lastDay",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "daysWithRows",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "KeeperGatewaySpendRow",
        "kind": "LinkedField",
        "name": "rows",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "keeperName",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "billingSource",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "requests",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "requestsWithAllowance",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "allowanceUsd",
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
    "name": "QuotasTabKeeperGatewaySpendQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "QuotasTabKeeperGatewaySpendQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "7b8818fc31b60d245d4e771210eda304",
    "id": "9773511ecf008beffd18cc9d34945a5a8189ac2c5408ebe70eb1139df4edeb81",
    "metadata": {},
    "name": "QuotasTabKeeperGatewaySpendQuery",
    "operationKind": "query",
    "text": "query QuotasTabKeeperGatewaySpendQuery(\n  $days: Int!\n) {\n  keeperGatewaySpend(days: $days) {\n    firstDay\n    lastDay\n    daysWithRows\n    rows {\n      keeperName\n      billingSource\n      requests\n      requestsWithAllowance\n      allowanceUsd\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "992b9367542a8d3dc0be6d8601b031e1";

export default node;
