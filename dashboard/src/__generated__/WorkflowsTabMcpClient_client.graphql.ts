/**
 * @generated SignedSource<<ef6ed55b432d5229d040e92083e410a9>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type AgentStatus = "ACTIVE" | "BUSY" | "INACTIVE" | "LISTENING" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type WorkflowsTabMcpClient_client$data = {
  readonly id: string;
  readonly name: string;
  readonly status: AgentStatus;
  readonly " $fragmentType": "WorkflowsTabMcpClient_client";
};
export type WorkflowsTabMcpClient_client$key = {
  readonly " $data"?: WorkflowsTabMcpClient_client$data;
  readonly " $fragmentSpreads": FragmentRefs<"WorkflowsTabMcpClient_client">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "WorkflowsTabMcpClient_client"
};

(node as any).hash = "77b05db5fd58d792339890ebc1e01c19";

export default node;
