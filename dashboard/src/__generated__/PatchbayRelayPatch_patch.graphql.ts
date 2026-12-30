/**
 * @generated SignedSource<<b4768e52315dffdacd4f7c1e3c778caa>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type PatchbayCableGeometry = "FEEDBACK" | "FORWARD" | "INTRA_BAY" | "%future added value";
export type PatchbayLaneArchetype = "GOAL" | "PIPELINE" | "SOLO" | "WATCH" | "%future added value";
export type PatchbayModuleKind = "ADDON" | "BOARD" | "FUSION" | "GOAL" | "GROUP" | "KEEPER" | "SCHEDULE" | "TASKS" | "TOOL" | "UTILITY" | "VERIFIER" | "WALK" | "%future added value";
export type PatchbayUndeliveredReason = "ADDON_AMBIGUOUS" | "ADDON_NOT_LIVE" | "GATE_SHUT" | "GATE_UNREAD" | "GOAL_LINKS_UNREAD" | "GROUP_MEMBERS_UNREAD" | "KEEPER_ABSENT" | "KEEPER_OWNER_UNREAD" | "NO_GROUP_MEMBER" | "NO_POINTER" | "OPERATOR_PATCH_REQUIRED" | "OWNER_MISMATCH" | "PATCH_OWNER_INACTIVE" | "QUORUM_SHORT" | "RECEIVER_REFUSED" | "SELF_RUNNING_LOOP" | "WRITER_FILTERED" | "%future added value";
export type PatchbayUtilityKind = "FUSION_FINAL" | "FUSION_INPUT" | "FUSION_JUDGE" | "FUSION_OUTPUT" | "FUSION_PANEL" | "GATE" | "SWITCH" | "%future added value";
export type PatchbayWakeMode = "AT_TICK" | "CARRY" | "NOW" | "STEER" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type PatchbayRelayPatch_patch$data = {
  readonly archetype: PatchbayLaneArchetype | null | undefined;
  readonly authority: {
    readonly __typename: string;
    readonly deletable: boolean;
    readonly editable: boolean;
    readonly mine?: boolean;
    readonly owner?: string;
  };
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
    readonly judge: string | null | undefined;
    readonly lastFiredAt: number | null | undefined;
    readonly lastSubjectKey: string | null | undefined;
    readonly members: ReadonlyArray<string> | null | undefined;
    readonly passage: {
      readonly recentDeliveries: ReadonlyArray<{
        readonly deliveredCount: number;
        readonly startsAt: number;
      }>;
      readonly undelivered: ReadonlyArray<{
        readonly lastAt: number;
        readonly reason: PatchbayUndeliveredReason;
      }>;
      readonly waiting: {
        readonly oldestAt: number | null | undefined;
        readonly rowCount: number;
        readonly turns: ReadonlyArray<{
          readonly keeperName: string;
          readonly startedAt: number;
        }>;
      } | null | undefined;
    } | null | undefined;
    readonly review: string | null | undefined;
    readonly toJack: string;
    readonly wake: PatchbayWakeMode;
    readonly whenFilter: string;
  }>;
  readonly cover: string | null | undefined;
  readonly description: string;
  readonly enabled: boolean;
  readonly id: string;
  readonly judges: ReadonlyArray<{
    readonly id: string;
    readonly instructions: string;
    readonly order: string | null | undefined;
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
  readonly outsideText: ReadonlyArray<{
    readonly ask: ReadonlyArray<string>;
    readonly keeper: string;
    readonly writers: ReadonlyArray<string>;
  }>;
  readonly revision: string;
  readonly selfRunningLoop: ReadonlyArray<{
    readonly cableId: string;
    readonly keeperName: string | null | undefined;
    readonly patchId: string;
  }> | null | undefined;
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
    readonly kind: PatchbayUtilityKind;
    readonly modelSeat: {
      readonly instructions: string;
      readonly maxOutputTokens: number | null | undefined;
      readonly minAnswered: number | null | undefined;
      readonly order: string | null | undefined;
      readonly timeoutS: number | null | undefined;
      readonly webTools: boolean;
    } | null | undefined;
  }>;
  readonly walks: ReadonlyArray<{
    readonly id: string;
    readonly instructions: string;
    readonly keeper: string;
    readonly memory: string;
    readonly review: string | null | undefined;
    readonly tools: ReadonlyArray<string>;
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

(node as any).hash = "6dbfa7e52e99844f3bc59b1d3f2c858c";

export default node;
