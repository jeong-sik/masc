/**
 * @generated SignedSource<<2a0989ae49e5cbb0219a9584d72f22ab>>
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
    readonly __typename: "GoalLinkedTasksCounted";
    readonly awaitingVerification: number;
    readonly done: number;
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

(node as any).hash = "379bd548eacb05eb397bb831cfb23006";

export default node;
