/**
 * @generated SignedSource<<04566068dd7c8ea11f00d7bd629ba957>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type EfficiencyTabCacheStats_stats$data = {
  readonly computing: number;
  readonly entries: number;
  readonly entriesTruncatedTo: number;
  readonly entryDetails: ReadonlyArray<{
    readonly __typename: string;
    readonly key?: string;
    readonly " $fragmentSpreads": FragmentRefs<"EfficiencyTabCacheEntryRow_entry">;
  }>;
  readonly expired: number;
  readonly fresh: number;
  readonly hitRatio: number;
  readonly hitsTotal: number;
  readonly maxEntries: number;
  readonly missesTotal: number;
  readonly stale: number;
  readonly timeoutCircuitOpen: number;
  readonly timeoutCircuitTracked: number;
  readonly " $fragmentType": "EfficiencyTabCacheStats_stats";
};
export type EfficiencyTabCacheStats_stats$key = {
  readonly " $data"?: EfficiencyTabCacheStats_stats$data;
  readonly " $fragmentSpreads": FragmentRefs<"EfficiencyTabCacheStats_stats">;
};

const node: ReaderFragment = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "key",
    "storageKey": null
  }
];
return {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "EfficiencyTabCacheStats_stats",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "entries",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "fresh",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "stale",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "expired",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "computing",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "maxEntries",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "hitsTotal",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "missesTotal",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "hitRatio",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "timeoutCircuitOpen",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "timeoutCircuitTracked",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "entriesTruncatedTo",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": null,
      "kind": "LinkedField",
      "name": "entryDetails",
      "plural": true,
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
          "selections": (v0/*:: as any*/),
          "type": "DashboardCacheReadyEntry",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": (v0/*:: as any*/),
          "type": "DashboardCacheComputingEntry",
          "abstractKey": null
        },
        {
          "args": null,
          "kind": "FragmentSpread",
          "name": "EfficiencyTabCacheEntryRow_entry"
        }
      ],
      "storageKey": null
    }
  ],
  "type": "DashboardCacheStats",
  "abstractKey": null
};
})();

(node as any).hash = "475606d7300fd793c2a0cc10a6367c56";

export default node;
