/**
 * @generated SignedSource<<cb88b0f128cc92aa2774524aefec8ab1>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type PatchbayLaneArchetype = "GOAL" | "PIPELINE" | "SOLO" | "WATCH" | "%future added value";
export type PatchbayUtilityKind = "GATE" | "JOIN" | "SWITCH" | "%future added value";
export type PatchbayWakeMode = "AT_TICK" | "CARRY" | "NOW" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type PatchbayRelayPatch_patch$data = {
  readonly archetype: PatchbayLaneArchetype | null | undefined;
  readonly cables: ReadonlyArray<{
    readonly excludeActor: boolean;
    readonly fromJack: string;
    readonly gate: string | null | undefined;
    readonly id: string;
    readonly lastDigest: string | null | undefined;
    readonly lastFiredAt: number | null | undefined;
    readonly lastSubjectKey: string | null | undefined;
    readonly toJack: string;
    readonly wake: PatchbayWakeMode;
    readonly whenFilter: string;
  }>;
  readonly cover: string | null | undefined;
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

(node as any).hash = "c89392fe9a13c66556469d739775e63f";

export default node;
