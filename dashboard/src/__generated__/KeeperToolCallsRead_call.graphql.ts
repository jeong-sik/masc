/**
 * @generated SignedSource<<b983bde21459eac0730a654c9af4bd1e>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type KeeperToolCallOutcome = "DEFERRED" | "FAILED" | "MALFORMED" | "SUCCEEDED" | "UNSETTLED" | "%future added value";
export type KeeperToolCallRecordKind = "LIFECYCLE_EVENT" | "TOOL_CALL" | "%future added value";
export type KeeperToolFailureClass = "DEPENDENCY_UNAVAILABLE" | "OPERATOR_CANCELLED" | "POLICY_REJECTION" | "RUNTIME_FAILURE" | "WORKFLOW_REJECTION" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type KeeperToolCallsRead_call$data = {
  readonly durationMs: number | null | undefined;
  readonly executionId: string | null | undefined;
  readonly failureClass: KeeperToolFailureClass | null | undefined;
  readonly hasMcpView: boolean;
  readonly inputFingerprint: string | null | undefined;
  readonly inputJson: string;
  readonly model: string | null | undefined;
  readonly outcome: KeeperToolCallOutcome;
  readonly output: string;
  readonly recordKind: KeeperToolCallRecordKind;
  readonly resultBytes: number | null | undefined;
  readonly storedOutput: {
    readonly bytes: number;
    readonly mime: string;
    readonly preview: string;
    readonly sha256: string;
  } | null | undefined;
  readonly taskId: string | null | undefined;
  readonly tool: string;
  readonly truncatedTo: number | null | undefined;
  readonly ts: number;
  readonly turnRef: string | null | undefined;
  readonly " $fragmentType": "KeeperToolCallsRead_call";
};
export type KeeperToolCallsRead_call$key = {
  readonly " $data"?: KeeperToolCallsRead_call$data;
  readonly " $fragmentSpreads": FragmentRefs<"KeeperToolCallsRead_call">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "KeeperToolCallsRead_call"
};

(node as any).hash = "459973808e988e08d014e7fc0f34bf9a";

export default node;
