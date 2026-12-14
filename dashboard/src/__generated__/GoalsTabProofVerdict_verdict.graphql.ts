/**
 * @generated SignedSource<<9dedd4d1e4c48d09d9656ffe6bfdcef7>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type GoalsTabProofVerdict_verdict$data = {
  readonly actor: string;
  readonly criterion: {
    readonly " $fragmentSpreads": FragmentRefs<"GoalsTabCriterion_criterion">;
  };
  readonly evidence: {
    readonly __typename: "EvidenceArtifact";
    readonly reference: string;
  } | {
    readonly __typename: "EvidenceBoardPost";
    readonly reference: string;
  } | {
    readonly __typename: "EvidenceFusionRun";
    readonly reference: string;
  } | {
    readonly __typename: "EvidenceNote";
    readonly reference: string;
  } | {
    readonly __typename: "EvidenceTask";
    readonly reference: string;
  } | {
    readonly __typename: "EvidenceUnresolvable";
    readonly reference: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
  readonly recordedAt: string;
  readonly requestId: string;
  readonly verificationRunId: string;
  readonly " $fragmentType": "GoalsTabProofVerdict_verdict";
};
export type GoalsTabProofVerdict_verdict$key = {
  readonly " $data"?: GoalsTabProofVerdict_verdict$data;
  readonly " $fragmentSpreads": FragmentRefs<"GoalsTabProofVerdict_verdict">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "GoalsTabProofVerdict_verdict"
};

(node as any).hash = "ea17a012adb783faf11681dfd52152fb";

export default node;
