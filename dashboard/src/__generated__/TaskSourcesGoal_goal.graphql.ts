/**
 * @generated SignedSource<<216138d1bbf441f4b52630a376c082f8>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type GoalPhaseKind = "AWAITING_CONFIRMATION" | "BLOCKED" | "COMPLETED" | "DROPPED" | "EXECUTING" | "PAUSED" | "VERIFYING" | "%future added value";
export type GoalResumablePhase = "AWAITING_CONFIRMATION" | "EXECUTING" | "VERIFYING" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type TaskSourcesGoal_goal$data = {
  readonly goalId: string;
  readonly phase: {
    readonly kind: GoalPhaseKind;
    readonly resumePhase: GoalResumablePhase | null | undefined;
  };
  readonly title: string;
  readonly " $fragmentType": "TaskSourcesGoal_goal";
};
export type TaskSourcesGoal_goal$key = {
  readonly " $data"?: TaskSourcesGoal_goal$data;
  readonly " $fragmentSpreads": FragmentRefs<"TaskSourcesGoal_goal">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "TaskSourcesGoal_goal"
};

(node as any).hash = "e261438bc9d3791da90f4fb430f5a1bf";

export default node;
