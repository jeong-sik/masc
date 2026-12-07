/**
 * @generated SignedSource<<3e7d5df59a6e99bae5323b8ebd7c40b1>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type PatchbayUtilityKind = "GATE" | "JOIN" | "SWITCH" | "%future added value";
export type PatchbayWakeMode = "AT_TICK" | "CARRY" | "NOW" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type PatchbayRelayPatch_patch$data = {
  readonly cables: ReadonlyArray<{
    readonly excludeActor: boolean;
    readonly fromJack: string;
    readonly gate: string | null | undefined;
    readonly id: string;
    readonly lastDigest: string | null | undefined;
    readonly toJack: string;
    readonly wake: PatchbayWakeMode;
    readonly whenFilter: string;
  }>;
  readonly description: string;
  readonly enabled: boolean;
  readonly id: string;
  readonly inserts: ReadonlyArray<{
    readonly gate: string | null | undefined;
    readonly handlerAddon: string | null | undefined;
    readonly id: string;
    readonly point: string;
    readonly targetScope: string;
  }>;
  readonly name: string;
  readonly operatorAuthority: boolean;
  readonly toml: string;
  readonly utilities: ReadonlyArray<{
    readonly branches: ReadonlyArray<{
      readonly branch: string;
      readonly whenFilter: string;
    }>;
    readonly gate: string | null | undefined;
    readonly id: string;
    readonly joinProgress: ReadonlyArray<{
      readonly arrived: number;
      readonly arrivedSlots: ReadonlyArray<string>;
      readonly subjectKey: string;
      readonly total: number;
    }>;
    readonly kind: PatchbayUtilityKind;
    readonly slots: ReadonlyArray<string>;
  }>;
  readonly " $fragmentType": "PatchbayRelayPatch_patch";
};
export type PatchbayRelayPatch_patch$key = {
  readonly " $data"?: PatchbayRelayPatch_patch$data;
  readonly " $fragmentSpreads": FragmentRefs<"PatchbayRelayPatch_patch">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "PatchbayRelayPatch_patch"
};

(node as any).hash = "8bc999e2918fc6e37ef42d03c4d835ca";

export default node;
