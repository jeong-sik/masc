/**
 * @generated SignedSource<<632140dfaddf74cd2afb990c5c347c1c>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type PatchbayMemberStatus = "BUSY" | "IDLE" | "%future added value";
export type PatchbayWakeMode = "AT_TICK" | "CARRY" | "NOW" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type PatchbayRelayGroup_group$data = {
  readonly description: string;
  readonly goals: ReadonlyArray<string>;
  readonly id: string;
  readonly inboxDepth: number;
  readonly inboxItems: ReadonlyArray<{
    readonly cableId: string;
    readonly eventId: string;
    readonly excludeActor: string | null | undefined;
    readonly fact: string;
    readonly itemId: string;
    readonly source: string;
    readonly subjectKey: string;
    readonly wake: PatchbayWakeMode;
  }>;
  readonly instructions: string;
  readonly members: ReadonlyArray<{
    readonly name: string;
    readonly status: PatchbayMemberStatus;
  }>;
  readonly name: string;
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

(node as any).hash = "8adb2223f5a880aadc4385e3c97cd3a6";

export default node;
