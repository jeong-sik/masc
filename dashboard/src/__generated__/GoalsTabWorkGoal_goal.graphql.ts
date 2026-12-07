/**
 * @generated SignedSource<<575aaa9c88c11dbe658d2b51d4061773>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type GoalActivitySource = "APPROVAL" | "GOAL_METADATA" | "MULTIPLE" | "RUNTIME" | "TASK" | "%future added value";
export type TaskStatusKind = "AWAITING_VERIFICATION" | "CANCELLED" | "CLAIMED" | "DONE" | "IN_PROGRESS" | "TODO" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type GoalsTabWorkGoal_goal$data = {
  readonly activity: {
    readonly __typename: "GoalActivityObserved";
    readonly lastActivityAt: string;
    readonly source: GoalActivitySource;
    readonly stagnationSeconds: number;
  } | {
    readonly __typename: "GoalActivityUnavailable";
    readonly unavailable: boolean;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
  readonly linkedTaskCount: number;
  readonly linkedTasks: ReadonlyArray<{
    readonly assignee: string | null | undefined;
    readonly priority: number;
    readonly status: TaskStatusKind;
    readonly taskId: string;
    readonly title: string;
  }>;
  readonly pendingApprovalCount: number;
  readonly " $fragmentSpreads": FragmentRefs<"GoalsTabCoreGoal_goal">;
  readonly " $fragmentType": "GoalsTabWorkGoal_goal";
};
export type GoalsTabWorkGoal_goal$key = {
  readonly " $data"?: GoalsTabWorkGoal_goal$data;
  readonly " $fragmentSpreads": FragmentRefs<"GoalsTabWorkGoal_goal">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "GoalsTabWorkGoal_goal"
};

(node as any).hash = "585a35fd7da0b05fadad251761b0dcc2";

export default node;
