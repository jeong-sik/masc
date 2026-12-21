/**
 * @generated SignedSource<<265fb658745df18d81ebe639438ab414>>
 * @relayHash d273c9a54b1d7f2cda6fea6c4eefb1ff
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 838eaadc73e287d693a3e0d0901541e3bbfc5d0f20d3251d31356889ac988ca2

import { ConcreteRequest } from 'relay-runtime';
export type GateConnectorNameScope = "CHANNEL" | "PERSON" | "SERVER" | "%future added value";
export type GateConnectorNamesReadQuery$variables = {
  afterId?: string | null | undefined;
  connector: string;
  limit?: number | null | undefined;
  scope: GateConnectorNameScope;
};
export type GateConnectorNamesReadQuery$data = {
  readonly gateConnectorNames: {
    readonly afterId: string | null | undefined;
    readonly connectorId: string;
    readonly hasMore: boolean;
    readonly mappings: ReadonlyArray<{
      readonly mappingId: string;
      readonly name: string;
    }>;
    readonly nextAfterId: string | null | undefined;
    readonly scope: GateConnectorNameScope;
    readonly total: number;
  };
};
export type GateConnectorNamesReadQuery = {
  response: GateConnectorNamesReadQuery$data;
  variables: GateConnectorNamesReadQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "afterId"
},
v1 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "connector"
},
v2 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "limit"
},
v3 = {
  "defaultValue": null,
  "kind": "LocalArgument",
  "name": "scope"
},
v4 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "afterId",
        "variableName": "afterId"
      },
      {
        "kind": "Variable",
        "name": "connector",
        "variableName": "connector"
      },
      {
        "kind": "Variable",
        "name": "limit",
        "variableName": "limit"
      },
      {
        "kind": "Variable",
        "name": "scope",
        "variableName": "scope"
      }
    ],
    "concreteType": "GateConnectorNames",
    "kind": "LinkedField",
    "name": "gateConnectorNames",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "connectorId",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "scope",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "total",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "hasMore",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "afterId",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "nextAfterId",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "GateConnectorNameMapping",
        "kind": "LinkedField",
        "name": "mappings",
        "plural": true,
        "selections": [
          {
            "alias": "mappingId",
            "args": null,
            "kind": "ScalarField",
            "name": "id",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "name",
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
      (v2/*:: as any*/),
      (v3/*:: as any*/)
    ],
    "kind": "Fragment",
    "metadata": null,
    "name": "GateConnectorNamesReadQuery",
    "selections": (v4/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [
      (v1/*:: as any*/),
      (v3/*:: as any*/),
      (v0/*:: as any*/),
      (v2/*:: as any*/)
    ],
    "kind": "Operation",
    "name": "GateConnectorNamesReadQuery",
    "selections": (v4/*:: as any*/)
  },
  "params": {
    "id": "838eaadc73e287d693a3e0d0901541e3bbfc5d0f20d3251d31356889ac988ca2",
    "metadata": {},
    "name": "GateConnectorNamesReadQuery",
    "operationKind": "query",
    "text": null
  }
};
})();

(node as any).hash = "749dfd59e6319a6c692fb658f27be939";

export default node;
