/**
 * @generated SignedSource<<c29eb9ba8029b40132b307330c8c56b4>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type AgentStatus = "ACTIVE" | "BUSY" | "INACTIVE" | "LISTENING" | "%future added value";
export type McpClientSource = "AGENT_RECORD" | "KEEPER_REGISTRY" | "WORKSPACE_STATE" | "%future added value";
export type ToolsTabMcpClientsQuery$variables = Record<PropertyKey, never>;
export type ToolsTabMcpClientsQuery$data = {
  readonly mcpClients: {
    readonly clients: ReadonlyArray<{
      readonly agentType: string;
      readonly capabilities: ReadonlyArray<string>;
      readonly currentTask: string | null | undefined;
      readonly id: string;
      readonly keeperId: string | null | undefined;
      readonly keeperName: string | null | undefined;
      readonly lastSeen: string | null | undefined;
      readonly name: string;
      readonly sessionBoundAt: string | null | undefined;
      readonly source: McpClientSource;
      readonly status: AgentStatus;
    }>;
    readonly generatedAt: string;
    readonly readFailures: ReadonlyArray<string>;
  };
};
export type ToolsTabMcpClientsQuery = {
  response: ToolsTabMcpClientsQuery$data;
  variables: ToolsTabMcpClientsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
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
];
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "ToolsTabMcpClientsQuery",
    "selections": (v0/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "ToolsTabMcpClientsQuery",
    "selections": (v0/*:: as any*/)
  },
  "params": {
    "cacheID": "ccacd5bb6e8ad416540cb25716a194aa",
    "id": null,
    "metadata": {},
    "name": "ToolsTabMcpClientsQuery",
    "operationKind": "query",
    "text": "query ToolsTabMcpClientsQuery {\n  mcpClients {\n    generatedAt\n    readFailures\n    clients {\n      id\n      name\n      agentType\n      keeperName\n      keeperId\n      status\n      source\n      currentTask\n      sessionBoundAt\n      lastSeen\n      capabilities\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "0ad62b76a86df2405b3aeea84ee60fe4";

export default node;
