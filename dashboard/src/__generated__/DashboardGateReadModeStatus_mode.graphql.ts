/**
 * @generated SignedSource<<d24fba077ef668e4d98a210c55d33b90>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type DashboardGateMode = "ALWAYS_ALLOW" | "AUTO_JUDGE" | "MANUAL" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type DashboardGateReadModeStatus_mode$data = {
  readonly __typename: "DashboardGateModeInvalid";
  readonly configured: boolean;
  readonly mode: DashboardGateMode;
  readonly readError: string;
  readonly " $fragmentType": "DashboardGateReadModeStatus_mode";
} | {
  readonly __typename: "DashboardGateModeReady";
  readonly configured: boolean;
  readonly mode: DashboardGateMode;
  readonly " $fragmentType": "DashboardGateReadModeStatus_mode";
} | {
  readonly __typename: "DashboardGateModeUnavailable";
  readonly configured: boolean;
  readonly mode: DashboardGateMode;
  readonly readError: string;
  readonly " $fragmentType": "DashboardGateReadModeStatus_mode";
} | {
  // This will never be '%other', but we need some
  // value in case none of the concrete values match.
  readonly __typename: "%other";
  readonly " $fragmentType": "DashboardGateReadModeStatus_mode";
};
export type DashboardGateReadModeStatus_mode$key = {
  readonly " $data"?: DashboardGateReadModeStatus_mode$data;
  readonly " $fragmentSpreads": FragmentRefs<"DashboardGateReadModeStatus_mode">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "DashboardGateReadModeStatus_mode"
};

(node as any).hash = "ab97d29d1095ca2fada1cde3b731edf2";

export default node;
