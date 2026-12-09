/**
 * @generated SignedSource<<c7cab0755c1c6c2e7ed82d7b99537045>>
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
    readonly unavailable: boolean;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
  readonly linkedTaskSummary: {
    readonly total: number;
  };
  readonly pendingApprovalCount: number;
  readonly tasks: ReadonlyArray<{
    readonly id: string;
    readonly lifecycle: {
      readonly __typename: "TaskAwaitingVerification";
      readonly assignee: string;
    } | {
      readonly __typename: "TaskClaimed";
      readonly assignee: string;
    } | {
      readonly __typename: "TaskDone";
      readonly assignee: string;
    } | {
      readonly __typename: "TaskInProgress";
      readonly assignee: string;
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

(node as any).hash = "45f538477a70f62fdec118dde0fee954";

export default node;
