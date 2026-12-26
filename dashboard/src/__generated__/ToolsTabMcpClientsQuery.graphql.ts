/**
 * @generated SignedSource<<5c726225ccf8e1c71ae7fda09bb0009e>>
 * @relayHash 7442b2f3df090677c009e805ba24a703
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 6d7c3313e74ed89e1ec7c1f7ce181d233fb9186630cbdd8b1462163d71c01478

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type ToolsTabMcpClientsQuery$variables = Record<PropertyKey, never>;
export type ToolsTabMcpClientsQuery$data = {
  readonly mcpClients: {
    readonly " $fragmentSpreads": FragmentRefs<"ToolsTabMcpClients_snapshot">;
  };
};
export type ToolsTabMcpClientsQuery = {
  response: ToolsTabMcpClientsQuery$data;
  variables: ToolsTabMcpClientsQuery$variables;
};

const node: ConcreteRequest = {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "ToolsTabMcpClientsQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "McpClientsSnapshot",
        "kind": "LinkedField",
        "name": "mcpClients",
        "plural": false,
        "selections": [
          {
            "args": null,
            "kind": "FragmentSpread",
            "name": "ToolsTabMcpClients_snapshot"
          }
        ],
        "storageKey": null
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "ToolsTabMcpClientsQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "McpClientsSnapshot",
        "kind": "LinkedField",
        "name": "mcpClients",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "generatedAt",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "readFailures",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "McpClient",
            "kind": "LinkedField",
            "name": "clients",
            "plural": true,
            "selections": [
              {
                "alias": null,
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
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "agentType",
                "storageKey": null
              },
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
                "name": "keeperId",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "status",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "currentTask",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "sessionBoundAt",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "lastSeen",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "capabilities",
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "7442b2f3df090677c009e805ba24a703",
    "id": "6d7c3313e74ed89e1ec7c1f7ce181d233fb9186630cbdd8b1462163d71c01478",
    "metadata": {},
    "name": "ToolsTabMcpClientsQuery",
    "operationKind": "query",
    "text": "query ToolsTabMcpClientsQuery {\n  mcpClients {\n    ...ToolsTabMcpClients_snapshot\n  }\n}\n\nfragment ToolsTabMcpClientRow_client on McpClient {\n  id\n  name\n  agentType\n  keeperName\n  keeperId\n  status\n  currentTask\n  sessionBoundAt\n  lastSeen\n  capabilities\n}\n\nfragment ToolsTabMcpClients_snapshot on McpClientsSnapshot {\n  generatedAt\n  readFailures\n  clients {\n    id\n    name\n    ...ToolsTabMcpClientRow_client\n  }\n}\n"
  }
};

(node as any).hash = "bc9254271843511a70ca1663195b3a52";

export default node;
