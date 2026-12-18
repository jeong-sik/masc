/**
 * @generated SignedSource<<a56fd1ef02d69841c6aa95ae1eff2750>>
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
  readonly pushedToOperator: boolean | null | undefined;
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

(node as any).hash = "7f100b35d6a38f5a3dc47960df5b054a";

export default node;
