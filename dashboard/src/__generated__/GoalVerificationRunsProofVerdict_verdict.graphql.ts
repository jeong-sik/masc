/**
 * @generated SignedSource<<fad0d1cb6b747b24531b45ee60e373ce>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type VerificationRunUnavailableReason = "ABSENT" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type GoalVerificationRunsProofVerdict_verdict$data = {
  readonly verificationRun: {
    readonly __typename: "GoalVerificationReviewRun";
    readonly GoalVerificationRunsRow_run: {
      readonly " $fragmentSpreads": FragmentRefs<"GoalVerificationRunsRow_run">;
    } | null | undefined;
  } | {
    readonly __typename: "GoalVerificationReviewRunUnavailable";
    readonly reason: VerificationRunUnavailableReason;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
  readonly " $fragmentType": "GoalVerificationRunsProofVerdict_verdict";
};
export type GoalVerificationRunsProofVerdict_verdict$key = {
  readonly " $data"?: GoalVerificationRunsProofVerdict_verdict$data;
  readonly " $fragmentSpreads": FragmentRefs<"GoalVerificationRunsProofVerdict_verdict">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "GoalVerificationRunsProofVerdict_verdict"
};

(node as any).hash = "9d032765ad254b8e034e4e82b63de0f8";

export default node;
