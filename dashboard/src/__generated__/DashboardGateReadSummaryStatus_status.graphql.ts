/**
 * @generated SignedSource<<f05723ee0ac88c9a4d0895dfab52e03a>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type DashboardGateAdvisoryJudgment = "APPROVE" | "DENY" | "REQUIRE_HUMAN" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type DashboardGateReadSummaryStatus_status$data = {
  readonly __typename: "DashboardGateSummaryAvailable";
  readonly summary: {
    readonly contextSummary: string;
    readonly generatedAt: number;
    readonly judgment: DashboardGateAdvisoryJudgment;
    readonly keyQuestions: ReadonlyArray<string>;
    readonly modelRunId: string;
    readonly rationale: string;
    readonly summaryVersion: number;
  };
  readonly " $fragmentType": "DashboardGateReadSummaryStatus_status";
} | {
  readonly __typename: "DashboardGateSummaryFailed";
  readonly reason: string;
  readonly " $fragmentType": "DashboardGateReadSummaryStatus_status";
} | {
  readonly __typename: "DashboardGateSummaryNotRequested";
  readonly notRequested: boolean;
  readonly " $fragmentType": "DashboardGateReadSummaryStatus_status";
} | {
  readonly __typename: "DashboardGateSummaryPending";
  readonly pending: boolean;
  readonly " $fragmentType": "DashboardGateReadSummaryStatus_status";
} | {
  // This will never be '%other', but we need some
  // value in case none of the concrete values match.
  readonly __typename: "%other";
  readonly " $fragmentType": "DashboardGateReadSummaryStatus_status";
};
export type DashboardGateReadSummaryStatus_status$key = {
  readonly " $data"?: DashboardGateReadSummaryStatus_status$data;
  readonly " $fragmentSpreads": FragmentRefs<"DashboardGateReadSummaryStatus_status">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "DashboardGateReadSummaryStatus_status"
};

(node as any).hash = "55ba6566ce5e2fbd6d48e6839d60b1e1";

export default node;
