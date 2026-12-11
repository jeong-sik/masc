/**
 * @generated SignedSource<<2d087e5723f472e90199770678e4c12b>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type GateConnectorConnection = "CONNECTED" | "CONNECTED_UNAVAILABLE" | "DISCONNECTED" | "OFFLINE" | "STALE" | "%future added value";
export type GateConnectorTargetKind = "CHANNEL" | "DIRECT_MESSAGES" | "SERVER" | "%future added value";
export type KeeperChannelBindingsQuery$variables = Record<PropertyKey, never>;
export type KeeperChannelBindingsQuery$data = {
  readonly gateConnectors: ReadonlyArray<{
    readonly bindings: {
      readonly __typename: "GateConnectorBindingsRead";
      readonly targets: ReadonlyArray<{
        readonly keeperName: string;
        readonly kind: GateConnectorTargetKind;
      }>;
    } | {
      readonly __typename: "GateConnectorBindingsUnreadable";
      readonly reason: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
    readonly connection: GateConnectorConnection;
    readonly connectorId: string;
    readonly displayName: string;
  }>;
};
export type KeeperChannelBindingsQuery = {
  response: KeeperChannelBindingsQuery$data;
  variables: KeeperChannelBindingsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "GateConnector",
    "kind": "LinkedField",
    "name": "gateConnectors",
    "plural": true,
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
        "name": "displayName",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "connection",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "bindings",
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
                "concreteType": "GateConnectorTarget",
                "kind": "LinkedField",
                "name": "targets",
                "plural": true,
                "selections": [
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
                    "name": "keeperName",
                    "storageKey": null
                  }
                ],
                "storageKey": null
              }
            ],
            "type": "GateConnectorBindingsRead",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "reason",
                "storageKey": null
              }
            ],
            "type": "GateConnectorBindingsUnreadable",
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
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "KeeperChannelBindingsQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "KeeperChannelBindingsQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "38ea3929430640e32e86bae259193717",
    "id": null,
    "metadata": {},
    "name": "KeeperChannelBindingsQuery",
    "operationKind": "query",
    "text": "query KeeperChannelBindingsQuery {\n  gateConnectors {\n    connectorId\n    displayName\n    connection\n    bindings {\n      __typename\n      ... on GateConnectorBindingsRead {\n        targets {\n          kind\n          keeperName\n        }\n      }\n      ... on GateConnectorBindingsUnreadable {\n        reason\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "84f3b8fc7576f7dbbb9587c1232dd0e9";

export default node;
