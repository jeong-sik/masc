/**
 * @generated SignedSource<<2e986bda230eff640f4fbf5b441f4414>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type DashboardCacheReadyState = "EXPIRED" | "FRESH" | "STALE" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type EfficiencyTabCacheEntryRow_entry$data = {
  readonly __typename: "DashboardCacheComputingEntry";
  readonly computingForMs: number;
  readonly hasStaleFallback: boolean;
  readonly key: string;
  readonly " $fragmentType": "EfficiencyTabCacheEntryRow_entry";
} | {
  readonly __typename: "DashboardCacheReadyEntry";
  readonly key: string;
  readonly staleRemainingMs: number;
  readonly state: DashboardCacheReadyState;
  readonly ttlRemainingMs: number;
  readonly " $fragmentType": "EfficiencyTabCacheEntryRow_entry";
} | {
  // This will never be '%other', but we need some
  // value in case none of the concrete values match.
  readonly __typename: "%other";
  readonly " $fragmentType": "EfficiencyTabCacheEntryRow_entry";
};
export type EfficiencyTabCacheEntryRow_entry$key = {
  readonly " $data"?: EfficiencyTabCacheEntryRow_entry$data;
  readonly " $fragmentSpreads": FragmentRefs<"EfficiencyTabCacheEntryRow_entry">;
};

const node: ReaderFragment = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "key",
  "storageKey": null
};
return {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "EfficiencyTabCacheEntryRow_entry",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "__typename",
      "storageKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        (v0/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "state",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "ttlRemainingMs",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "staleRemainingMs",
          "storageKey": null
        }
      ],
      "type": "DashboardCacheReadyEntry",
      "abstractKey": null
    },
    {
      "kind": "InlineFragment",
      "selections": [
        (v0/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "computingForMs",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "hasStaleFallback",
          "storageKey": null
        }
      ],
      "type": "DashboardCacheComputingEntry",
      "abstractKey": null
    }
  ],
  "type": "DashboardCacheEntry",
  "abstractKey": "__isDashboardCacheEntry"
};
})();

(node as any).hash = "0ab74a1ee87fc93a91b9b4aae75a6bcc";

export default node;
