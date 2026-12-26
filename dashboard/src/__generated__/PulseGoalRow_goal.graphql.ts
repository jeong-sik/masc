/**
 * @generated SignedSource<<f2eb6459ab8133fba3cb7e98f23e4650>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type GoalPhaseKind = "AWAITING_CONFIRMATION" | "BLOCKED" | "COMPLETED" | "DROPPED" | "EXECUTING" | "PAUSED" | "VERIFYING" | "%future added value";
export type GoalResumablePhase = "AWAITING_CONFIRMATION" | "EXECUTING" | "VERIFYING" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type PulseGoalRow_goal$data = {
  readonly goalId: string;
  readonly linkedKeeperNames: ReadonlyArray<string>;
  readonly linkedTaskSummary: {
    readonly awaitingVerification: number;
    readonly done: number;
    readonly total: number;
  };
  readonly pendingApprovalCount: number;
  readonly phase: {
    readonly kind: GoalPhaseKind;
    readonly resumePhase: GoalResumablePhase | null | undefined;
  };
  readonly title: string;
  readonly updatedAt: string;
  readonly " $fragmentType": "PulseGoalRow_goal";
};
export type PulseGoalRow_goal$key = {
  readonly " $data"?: PulseGoalRow_goal$data;
  readonly " $fragmentSpreads": FragmentRefs<"PulseGoalRow_goal">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "PulseGoalRow_goal"
};

(node as any).hash = "0554418237a779e89c862f87367884f8";

export default node;
