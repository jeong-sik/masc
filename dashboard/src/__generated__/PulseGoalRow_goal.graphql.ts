/**
 * @generated SignedSource<<33019287c29b7edb25750a977686f46d>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type GoalPhaseKind = "AWAITING_CONFIRMATION" | "BLOCKED" | "COMPLETED" | "DROPPED" | "EXECUTING" | "PAUSED" | "VERIFYING" | "%future added value";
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

(node as any).hash = "16ea6e157fc519893322067cbdbd3055";

export default node;
