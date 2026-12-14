/**
 * @generated SignedSource<<bfd56356fa14c78326649ee6e30598a4>>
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
    readonly runId: string;
  } | {
    readonly __typename: "GoalVerificationReviewRunUnavailable";
    readonly reason: VerificationRunUnavailableReason;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
  readonly verificationRunId: string;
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

(node as any).hash = "a6e79c8af494dcda7f7d809f3605f65a";

export default node;
