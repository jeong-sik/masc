/**
 * @generated SignedSource<<bc86401064ca0f2f293e93d3cf7138ac>>
 * @relayHash 27749be37edaac2613755283d947a49b
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 3a6616f360b992af315bcfcd236f5bc02e854fa26755387c9ee6519862f945d8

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
                "name": "source",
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
    "cacheID": "27749be37edaac2613755283d947a49b",
    "id": "3a6616f360b992af315bcfcd236f5bc02e854fa26755387c9ee6519862f945d8",
    "metadata": {},
    "name": "ToolsTabMcpClientsQuery",
    "operationKind": "query",
    "text": "query ToolsTabMcpClientsQuery {\n  mcpClients {\n    ...ToolsTabMcpClients_snapshot\n  }\n}\n\nfragment ToolsTabMcpClientRow_client on McpClient {\n  id\n  name\n  agentType\n  keeperName\n  keeperId\n  status\n  source\n  currentTask\n  sessionBoundAt\n  lastSeen\n  capabilities\n}\n\nfragment ToolsTabMcpClients_snapshot on McpClientsSnapshot {\n  generatedAt\n  readFailures\n  clients {\n    id\n    name\n    ...ToolsTabMcpClientRow_client\n  }\n}\n"
  }
};

(node as any).hash = "bc9254271843511a70ca1663195b3a52";

export default node;
