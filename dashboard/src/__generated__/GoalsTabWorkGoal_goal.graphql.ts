/**
 * @generated SignedSource<<49598a695654e73054607c0c68971375>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type GoalActivitySource = "APPROVAL" | "GOAL_METADATA" | "MULTIPLE" | "RUNTIME" | "TASK" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type GoalsTabWorkGoal_goal$data = {
  readonly activity: {
    readonly __typename: "GoalActivityObserved";
    readonly lastActivityAt: string;
    readonly source: GoalActivitySource;
    readonly stagnationSeconds: number;
  } | {
    readonly __typename: "GoalActivityUnavailable";
    readonly detail: string;
    readonly unavailable: boolean;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
  readonly linkedTaskSummary: {
    readonly archived: number;
    readonly total: number;
  };
  readonly pendingApprovalCount: number;
  readonly tasks: ReadonlyArray<{
    readonly id: string;
    readonly lifecycle: {
      readonly __typename: "TaskAwaitingVerification";
      readonly assigneeName: string;
    } | {
      readonly __typename: "TaskClaimed";
      readonly assigneeName: string;
    } | {
      readonly __typename: "TaskDone";
      readonly assigneeName: string;
    } | {
      readonly __typename: "TaskInProgress";
      readonly assigneeName: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
    readonly priority: number;
    readonly taskId: string;
    readonly title: string;
  }>;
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

(node as any).hash = "c94f2cb63442e152d34c0d7eba42cdca";

export default node;
