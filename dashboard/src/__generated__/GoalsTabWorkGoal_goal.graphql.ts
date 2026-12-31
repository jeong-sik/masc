/**
 * @generated SignedSource<<2ddfb332f37f7c1b7900db2587b10c2f>>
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
    readonly __typename: "GoalLinkedTasksCounted";
    readonly archived: number;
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

(node as any).hash = "b2d64fff93381879a6e22cb103f47fe0";

export default node;
