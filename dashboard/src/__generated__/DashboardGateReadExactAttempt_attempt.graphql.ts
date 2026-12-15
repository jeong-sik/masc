/**
 * @generated SignedSource<<9c89e8c85f995f0609550820e19ac922>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type DashboardGateExactAttemptQuarantineCause = "ATTEMPT_REPLAY" | "CANCELLATION" | "DOMAIN_INVALID_OUTPUT" | "FLOW_EXECUTION_FAILED" | "TERMINAL_PERSISTENCE_FAILURE" | "%future added value";
export type DashboardGateExactAttemptStatus = "COMPLETED" | "DISPATCH_UNCERTAIN" | "QUARANTINED" | "RELEASED_BEFORE_DISPATCH" | "RELEASED_RECOVERY_REQUIRED" | "RESTART_QUARANTINED" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type DashboardGateReadExactAttempt_attempt$data = {
  readonly __typename: "DashboardGateExactAttemptBound";
  readonly approvalId: string;
  readonly callId: string;
  readonly inputHash: string;
  readonly planFingerprint: string;
  readonly quarantineCause: DashboardGateExactAttemptQuarantineCause | null | undefined;
  readonly requestBodySha256: string;
  readonly sequence: number;
  readonly slotId: string;
  readonly status: DashboardGateExactAttemptStatus;
  readonly " $fragmentType": "DashboardGateReadExactAttempt_attempt";
} | {
  readonly __typename: "DashboardGateExactAttemptUnbound";
  readonly unbound: boolean;
  readonly " $fragmentType": "DashboardGateReadExactAttempt_attempt";
} | {
  // This will never be '%other', but we need some
  // value in case none of the concrete values match.
  readonly __typename: "%other";
  readonly " $fragmentType": "DashboardGateReadExactAttempt_attempt";
};
export type DashboardGateReadExactAttempt_attempt$key = {
  readonly " $data"?: DashboardGateReadExactAttempt_attempt$data;
  readonly " $fragmentSpreads": FragmentRefs<"DashboardGateReadExactAttempt_attempt">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "DashboardGateReadExactAttempt_attempt"
};

(node as any).hash = "5f75a7bcae788d2dfb04e08a42d90d5d";

export default node;
