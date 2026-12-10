/**
 * @generated SignedSource<<3b37350d84f7a85b12ac2420728582ff>>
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
    readonly patchId: string;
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
  readonly outJacks: ReadonlyArray<{
    readonly jack: string;
    readonly produced: boolean;
  }>;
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

(node as any).hash = "22e679b3cf293218e862675f8ebca10b";

export default node;
