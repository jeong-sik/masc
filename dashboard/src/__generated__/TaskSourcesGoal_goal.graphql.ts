/**
 * @generated SignedSource<<82914ba583a159dca4e92c165c4441a8>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type GoalPhaseKind = "AWAITING_CONFIRMATION" | "BLOCKED" | "COMPLETED" | "DROPPED" | "EXECUTING" | "PAUSED" | "VERIFYING" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type TaskSourcesGoal_goal$data = {
  readonly goalId: string;
  readonly phase: {
    readonly kind: GoalPhaseKind;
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

(node as any).hash = "84d3d472f31aeb06cc6de936fbc087fb";

export default node;
