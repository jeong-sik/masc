/**
 * @generated SignedSource<<37efa2fe941d3ab9576cb18280965401>>
 * @relayHash 30867db6f9a751f771e16d4c604e2e4f
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID e1c7975bf245739f0b91ed2aa0e041e046b01c620f11841f22104228d42e3319

import { ConcreteRequest } from 'relay-runtime';
export type GateConnectorConnectionState = "CONNECTED" | "CONNECTED_UNAVAILABLE" | "DISCONNECTED" | "OFFLINE" | "STALE" | "%future added value";
export type GateConnectorSlackAppPhase = "CLOSED" | "OPEN" | "REFUSED" | "VERIFYING" | "%future added value";
export type GateConnectorTargetKind = "CHANNEL" | "SERVER" | "%future added value";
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
    } | null | undefined;
    readonly connection: GateConnectorConnectionState;
    readonly connectorId: string;
    readonly displayName: string;
    readonly gateway: {
      readonly slackApps: {
        readonly apps: ReadonlyArray<{
          readonly connected: boolean;
          readonly keeperName: string;
          readonly phase: GateConnectorSlackAppPhase;
        }>;
        readonly folderError: string | null | undefined;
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
  "name": "keeperName",
  "storageKey": null
},
v1 = [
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
                  (v0/*:: as any*/)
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
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "folderError",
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
    "selections": (v1/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "KeeperChannelBindingsQuery",
    "selections": (v1/*:: as any*/)
  },
  "params": {
    "cacheID": "30867db6f9a751f771e16d4c604e2e4f",
    "id": "e1c7975bf245739f0b91ed2aa0e041e046b01c620f11841f22104228d42e3319",
    "metadata": {},
    "name": "KeeperChannelBindingsQuery",
    "operationKind": "query",
    "text": "query KeeperChannelBindingsQuery {\n  gateConnectors {\n    connectorId\n    displayName\n    connection\n    bindings {\n      __typename\n      ... on GateConnectorBindingsRead {\n        targets {\n          kind\n          keeperName\n        }\n      }\n      ... on GateConnectorBindingsUnreadable {\n        reason\n      }\n    }\n    gateway {\n      slackApps {\n        apps {\n          keeperName\n          phase\n          connected\n        }\n        folderError\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "42648d070ab636094d38fbc9b415dbe3";

export default node;
