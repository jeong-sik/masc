/**
 * @generated SignedSource<<57b2b70850264b66df794991c88f4717>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type KeeperToolCallsRead_window$data = {
  readonly calls: ReadonlyArray<{
    readonly " $fragmentSpreads": FragmentRefs<"KeeperToolCallsRead_call">;
  }>;
  readonly from: number;
  readonly health: string;
  readonly keeper: string;
  readonly ledgerFrom: number | null | undefined;
  readonly staleReason: string | null | undefined;
  readonly truncated: boolean;
  readonly until: number;
  readonly " $fragmentType": "KeeperToolCallsRead_window";
};
export type KeeperToolCallsRead_window$key = {
  readonly " $data"?: KeeperToolCallsRead_window$data;
  readonly " $fragmentSpreads": FragmentRefs<"KeeperToolCallsRead_window">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "KeeperToolCallsRead_window"
};

(node as any).hash = "aadeabe490e306c9bb7a444eecb27adb";

export default node;
