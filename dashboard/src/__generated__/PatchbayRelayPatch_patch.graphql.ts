/**
 * @generated SignedSource<<acea55094df09f58560ed4b5c191a1dd>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type PatchbayCableGeometry = "FEEDBACK" | "FORWARD" | "INTRA_BAY" | "%future added value";
export type PatchbayLaneArchetype = "GOAL" | "PIPELINE" | "SOLO" | "WATCH" | "%future added value";
export type PatchbayModuleKind = "ADDON" | "BOARD" | "FUSION" | "GOAL" | "GROUP" | "KEEPER" | "SCHEDULE" | "TASKS" | "TOOL" | "UTILITY" | "VERIFIER" | "%future added value";
export type PatchbayUtilityKind = "FUSION_FINAL" | "FUSION_INPUT" | "FUSION_JUDGE" | "FUSION_OUTPUT" | "FUSION_PANEL" | "GATE" | "JOIN" | "SWITCH" | "%future added value";
export type PatchbayWakeMode = "AT_TICK" | "CARRY" | "NOW" | "STEER" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type PatchbayRelayPatch_patch$data = {
  readonly archetype: PatchbayLaneArchetype | null | undefined;
  readonly bays: ReadonlyArray<{
    readonly bayId: string;
    readonly modules: ReadonlyArray<string>;
    readonly title: string;
  }>;
  readonly cables: ReadonlyArray<{
    readonly excludeActor: boolean;
    readonly fromJack: string;
    readonly fromJackProduced: boolean;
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
  readonly layout: {
    readonly bays: ReadonlyArray<{
      readonly bayId: string;
      readonly index: number;
      readonly modules: ReadonlyArray<{
        readonly address: string;
        readonly kind: PatchbayModuleKind;
        readonly slotIndex: number;
      }>;
      readonly pinned: boolean;
      readonly title: string;
    }>;
    readonly cables: ReadonlyArray<{
      readonly cableId: string;
      readonly fromBay: number;
      readonly fromSlot: number;
      readonly geometry: PatchbayCableGeometry;
      readonly toBay: number;
      readonly toSlot: number;
    }>;
  } | null | undefined;
  readonly mounted: ReadonlyArray<string>;
  readonly name: string;
  readonly operatorAuthority: boolean;
  readonly toml: string;
  readonly utilities: ReadonlyArray<{
    readonly branches: ReadonlyArray<{
      readonly branch: string;
      readonly whenFilter: string;
    }>;
    readonly fusionMember: string | null | undefined;
    readonly fusionPreset: string | null | undefined;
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

(node as any).hash = "96b082e3dc187abcbce923f16dc67862";

export default node;
