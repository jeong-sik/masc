/**
 * @generated SignedSource<<c00a975f0d825d2e5d60c04464926889>>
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
  readonly linkedTaskSummary: {
    readonly __typename: "GoalLinkedTasksCounted";
    readonly awaitingVerification: number;
    readonly done: number;
    readonly keeperNames: ReadonlyArray<string> | null | undefined;
    readonly total: number;
  } | {
    readonly __typename: "GoalLinkedTasksUncounted";
    readonly detail: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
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

(node as any).hash = "cf92964c9b351e1980c3de7772678934";

export default node;
