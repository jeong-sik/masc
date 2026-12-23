/**
 * @generated SignedSource<<e39bcb7d8e52362a846b2f3c32c69362>>
 * @relayHash 43b7c267bc88b7e27dc9656d0fad8f86
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID a18c4b7f9012fa9d5c2e6d878727f7dbf7bc4af7370ca76b8941c320e1f3f297

import { ConcreteRequest } from 'relay-runtime';
export type ConnectorFeedNewsQuery$variables = {
  first: number;
  keepers?: ReadonlyArray<string> | null | undefined;
};
export type ConnectorFeedNewsQuery$data = {
  readonly connectorTurns: {
    readonly edges: ReadonlyArray<{
      readonly node: {
        readonly id: string;
      };
    }>;
  };
};
export type ConnectorFeedNewsQuery = {
  response: ConnectorFeedNewsQuery$data;
  variables: ConnectorFeedNewsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "first"
  },
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "keepers"
  }
],
v1 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "first",
        "variableName": "first"
      },
      {
        "kind": "Variable",
        "name": "keepers",
        "variableName": "keepers"
      }
    ],
    "concreteType": "ConnectorTurnsConnection",
    "kind": "LinkedField",
    "name": "connectorTurns",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "ConnectorTurnsEdge",
        "kind": "LinkedField",
        "name": "edges",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "concreteType": "KeeperTurn",
            "kind": "LinkedField",
            "name": "node",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "id",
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
    "name": "ConnectorFeedNewsQuery",
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "ConnectorFeedNewsQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "43b7c267bc88b7e27dc9656d0fad8f86",
    "id": "a18c4b7f9012fa9d5c2e6d878727f7dbf7bc4af7370ca76b8941c320e1f3f297",
    "metadata": {},
    "name": "ConnectorFeedNewsQuery",
    "operationKind": "query",
    "text": "query ConnectorFeedNewsQuery(\n  $first: Int!\n  $keepers: [String!]\n) {\n  connectorTurns(first: $first, keepers: $keepers) {\n    edges {\n      node {\n        id\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "aa948198f0fdf9e1f277409a94d09c80";

export default node;
