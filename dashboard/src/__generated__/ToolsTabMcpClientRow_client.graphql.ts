/**
 * @generated SignedSource<<605ed78e6c634c2b97782236d277c630>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type AgentStatus = "ACTIVE" | "BUSY" | "INACTIVE" | "LISTENING" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type ToolsTabMcpClientRow_client$data = {
  readonly agentType: string;
  readonly capabilities: ReadonlyArray<string>;
  readonly currentTask: string | null | undefined;
  readonly id: string;
  readonly keeperId: string | null | undefined;
  readonly keeperName: string | null | undefined;
  readonly lastSeen: string | null | undefined;
  readonly name: string;
  readonly sessionBoundAt: string | null | undefined;
  readonly status: AgentStatus;
  readonly " $fragmentType": "ToolsTabMcpClientRow_client";
};
export type ToolsTabMcpClientRow_client$key = {
  readonly " $data"?: ToolsTabMcpClientRow_client$data;
  readonly " $fragmentSpreads": FragmentRefs<"ToolsTabMcpClientRow_client">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "ToolsTabMcpClientRow_client",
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
  "type": "McpClient",
  "abstractKey": null
};

(node as any).hash = "8b66e2af4dca23702ef4d313a3c13a7b";

export default node;
