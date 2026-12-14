/**
 * @generated SignedSource<<0ce16769b16e5388e35b46113a20ea53>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type PatchbayMemberStatus = "BUSY" | "IDLE" | "STOPPED" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type PatchbayRelayGroup_group$data = {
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

(node as any).hash = "0d5b0849d32abf9dc8c0b0f88922a9a3";

export default node;
