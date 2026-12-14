/**
 * @generated SignedSource<<9fd43ef6fe3bface7c7a17517e58439b>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type GoalMeasureDirection = "AT_LEAST" | "AT_MOST" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type GoalsTabMeasure_measure$data = {
  readonly __typename: "GoalCountMeasure";
  readonly noun: string;
  readonly total: number;
  readonly " $fragmentType": "GoalsTabMeasure_measure";
} | {
  readonly __typename: "GoalDoneWhenMeasure";
  readonly condition: string;
  readonly " $fragmentType": "GoalsTabMeasure_measure";
} | {
  readonly __typename: "GoalQuantityMeasure";
  readonly direction: GoalMeasureDirection;
  readonly target: number;
  readonly unit: string;
  readonly " $fragmentType": "GoalsTabMeasure_measure";
} | {
  // This will never be '%other', but we need some
  // value in case none of the concrete values match.
  readonly __typename: "%other";
  readonly " $fragmentType": "GoalsTabMeasure_measure";
};
export type GoalsTabMeasure_measure$key = {
  readonly " $data"?: GoalsTabMeasure_measure$data;
  readonly " $fragmentSpreads": FragmentRefs<"GoalsTabMeasure_measure">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "GoalsTabMeasure_measure"
};

(node as any).hash = "507c3cc8d0c7832c8b99aa7b96b6e6f6";

export default node;
