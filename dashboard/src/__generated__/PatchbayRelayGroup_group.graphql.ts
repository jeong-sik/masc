/**
 * @generated SignedSource<<7f541b3d976e1f5e2e3510c67702232b>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type PatchbayCheckRunCanceller = "KEEPER" | "OPERATOR" | "%future added value";
export type PatchbayCheckRunEnding = "BOX_FAILED" | "CANCELLED_BY_KEEPER" | "CANCELLED_BY_OPERATOR" | "COMMAND_UNREACHED" | "FAILED" | "INTERRUPTED" | "NO_VERDICT" | "PASSED" | "RUN_RAISED" | "STOPPED" | "TIMED_OUT" | "%future added value";
export type PatchbayMemberStatus = "BUSY" | "IDLE" | "STOPPED" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type PatchbayRelayGroup_group$data = {
  readonly checkRuns: {
    readonly __typename: "PatchbayCheckRunsListing";
    readonly endVerified: boolean;
    readonly runs: ReadonlyArray<{
      readonly artifacts: ReadonlyArray<string>;
      readonly check: string;
      readonly id: string;
      readonly keeper: string;
      readonly runner: string;
      readonly startedAt: number;
      readonly status: {
        readonly __typename: "PatchbayCheckRunEnded";
        readonly endedAt: number;
        readonly ending: PatchbayCheckRunEnding;
        readonly failedSteps: ReadonlyArray<string>;
        readonly sentence: string;
      } | {
        readonly __typename: "PatchbayCheckRunRunning";
        readonly stopRequestedBy: PatchbayCheckRunCanceller | null | undefined;
      } | {
        // This will never be '%other', but we need some
        // value in case none of the concrete values match.
        readonly __typename: "%other";
      };
      readonly task: string;
      readonly timeoutSec: number;
    }>;
    readonly unreadableRows: number;
  } | {
    readonly __typename: "PatchbayCheckRunsUnavailable";
    readonly reason: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
  readonly checks: ReadonlyArray<{
    readonly argv: ReadonlyArray<string>;
    readonly harnessSha256: string | null | undefined;
    readonly name: string;
    readonly runner: string | null | undefined;
    readonly steps: ReadonlyArray<string>;
    readonly timeoutSec: number | null | undefined;
  }>;
  readonly description: string;
  readonly goals: ReadonlyArray<string>;
  readonly id: string;
  readonly instructions: string;
  readonly members: ReadonlyArray<{
    readonly name: string;
    readonly status: PatchbayMemberStatus;
  }>;
  readonly name: string;
  readonly outJacks: ReadonlyArray<{
    readonly jack: string;
    readonly produced: boolean;
  }>;
  readonly requiredIdentities: ReadonlyArray<string>;
  readonly " $fragmentType": "PatchbayRelayGroup_group";
};
export type PatchbayRelayGroup_group$key = {
  readonly " $data"?: PatchbayRelayGroup_group$data;
  readonly " $fragmentSpreads": FragmentRefs<"PatchbayRelayGroup_group">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "PatchbayRelayGroup_group"
};

(node as any).hash = "547d7d264385b3bf998bdb054f06bb7c";

export default node;
