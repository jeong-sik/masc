/**
 * @generated SignedSource<<2269de556a4f314d2fb26fcb364aa0df>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type GateConnectorConnection = "CONNECTED" | "CONNECTED_UNAVAILABLE" | "DISCONNECTED" | "OFFLINE" | "STALE" | "%future added value";
export type GateConnectorSlackAppKind = "KEEPER" | "SHARED" | "%future added value";
export type GateConnectorSlackAppPhase = "CLOSED" | "NOT_CONFIGURED" | "OPEN" | "REFUSED" | "ROWS_REMAIN" | "VERIFYING" | "%future added value";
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
    readonly gateway: {
      readonly slackApps: {
        readonly apps: ReadonlyArray<{
          readonly connected: boolean;
          readonly keeperName: string | null | undefined;
          readonly kind: GateConnectorSlackAppKind;
          readonly phase: GateConnectorSlackAppPhase;
        }>;
      } | null | undefined;
    } | null | undefined;
  }>;
};
export type KeeperChannelBindingsQuery = {
  response: KeeperChannelBindingsQuery$data;
  variables: KeeperChannelBindingsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "keeperName",
  "storageKey": null
},
v2 = [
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
                  (v0/*:: as any*/),
                  (v1/*:: as any*/)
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
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "GateConnectorGateway",
        "kind": "LinkedField",
        "name": "gateway",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "concreteType": "GateConnectorSlackApps",
            "kind": "LinkedField",
            "name": "slackApps",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "GateConnectorSlackApp",
                "kind": "LinkedField",
                "name": "apps",
                "plural": true,
                "selections": [
                  (v0/*:: as any*/),
                  (v1/*:: as any*/),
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
                    "name": "connected",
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
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "KeeperChannelBindingsQuery",
    "selections": (v2/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "KeeperChannelBindingsQuery",
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "cacheID": "b68e9a42791a1bd4287bb0fd13b3b85c",
    "id": null,
    "metadata": {},
    "name": "KeeperChannelBindingsQuery",
    "operationKind": "query",
    "text": "query KeeperChannelBindingsQuery {\n  gateConnectors {\n    connectorId\n    displayName\n    connection\n    bindings {\n      __typename\n      ... on GateConnectorBindingsRead {\n        targets {\n          kind\n          keeperName\n        }\n      }\n      ... on GateConnectorBindingsUnreadable {\n        reason\n      }\n    }\n    gateway {\n      slackApps {\n        apps {\n          kind\n          keeperName\n          phase\n          connected\n        }\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "a29c92858abe6a71fafb3933af62bf2a";

export default node;
