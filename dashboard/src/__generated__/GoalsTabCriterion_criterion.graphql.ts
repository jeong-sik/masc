/**
 * @generated SignedSource<<fd136acb9a75ca3744a626bac5b0dd8b>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type GoalsTabCriterion_criterion$data = {
  readonly measure: {
    readonly " $fragmentSpreads": FragmentRefs<"GoalsTabMeasure_measure">;
  };
  readonly procedure: string;
  readonly revision: string;
  readonly title: string;
  readonly " $fragmentType": "GoalsTabCriterion_criterion";
};
export type GoalsTabCriterion_criterion$key = {
  readonly " $data"?: GoalsTabCriterion_criterion$data;
  readonly " $fragmentSpreads": FragmentRefs<"GoalsTabCriterion_criterion">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "GoalsTabCriterion_criterion"
};

(node as any).hash = "6dad5f819b7b10f70d5ea1919a69b0d3";

export default node;
