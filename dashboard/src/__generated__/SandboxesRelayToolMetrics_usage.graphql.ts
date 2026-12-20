/**
 * @generated SignedSource<<644c4e74a51d47b43ef545d92bcbf088>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type SandboxToolAbsence = "CALLER_OMITTED" | "NOT_REQUESTED" | "READ_FAILED" | "%future added value";
export type SandboxToolCoverage = "ALL_RECORDED" | "ATTRIBUTED_ONLY" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type SandboxesRelayToolMetrics_usage$data = {
  readonly __typename: "SandboxToolMeasurement";
  readonly coverage: SandboxToolCoverage;
  readonly stats: {
    readonly " $fragmentSpreads": FragmentRefs<"ToolSeriesStat_stat">;
  };
  readonly " $fragmentType": "SandboxesRelayToolMetrics_usage";
} | {
  readonly __typename: "SandboxToolUnobserved";
  readonly reason: SandboxToolAbsence;
  readonly " $fragmentType": "SandboxesRelayToolMetrics_usage";
} | {
  // This will never be '%other', but we need some
  // value in case none of the concrete values match.
  readonly __typename: "%other";
  readonly " $fragmentType": "SandboxesRelayToolMetrics_usage";
};
export type SandboxesRelayToolMetrics_usage$key = {
  readonly " $data"?: SandboxesRelayToolMetrics_usage$data;
  readonly " $fragmentSpreads": FragmentRefs<"SandboxesRelayToolMetrics_usage">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "SandboxesRelayToolMetrics_usage"
};

(node as any).hash = "7548a3f7015f06d4539c35618e0ea5c6";

export default node;
