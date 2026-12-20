/**
 * @generated SignedSource<<5378b1f603429577e11a21135b247e8d>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type ToolSeriesStat_stat$data = {
  readonly callCount: number;
  readonly deferredCount: number;
  readonly failureClasses: {
    readonly dependencyUnavailable: number;
    readonly operatorCancelled: number;
    readonly policyRejection: number;
    readonly runtimeFailure: number;
    readonly workflowRejection: number;
  };
  readonly failureCount: number;
  readonly failureUnclassifiedCount: number;
  readonly maxMs: number | null | undefined;
  readonly p50Ms: number | null | undefined;
  readonly p95Ms: number | null | undefined;
  readonly totalMs: number;
  readonly " $fragmentType": "ToolSeriesStat_stat";
};
export type ToolSeriesStat_stat$key = {
  readonly " $data"?: ToolSeriesStat_stat$data;
  readonly " $fragmentSpreads": FragmentRefs<"ToolSeriesStat_stat">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "ToolSeriesStat_stat"
};

(node as any).hash = "c86c27998412f572c93a9bd8ad530e3f";

export default node;
