/**
 * @generated SignedSource<<a9eab5d1c4c01645bc5b74f211561982>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type GoalPhaseKind = "AWAITING_CONFIRMATION" | "BLOCKED" | "COMPLETED" | "DROPPED" | "EXECUTING" | "PAUSED" | "VERIFYING" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type ShellAwaitingGoal_goal$data = {
  readonly goalId: string;
  readonly phase: {
    readonly kind: GoalPhaseKind;
  };
  readonly title: string;
  readonly updatedAt: string;
  readonly " $fragmentType": "ShellAwaitingGoal_goal";
};
export type ShellAwaitingGoal_goal$key = {
  readonly " $data"?: ShellAwaitingGoal_goal$data;
  readonly " $fragmentSpreads": FragmentRefs<"ShellAwaitingGoal_goal">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "ShellAwaitingGoal_goal"
};

(node as any).hash = "48eefcabe0a585cf20a25796642b450b";

export default node;
