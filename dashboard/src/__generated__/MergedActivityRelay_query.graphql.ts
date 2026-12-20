/**
 * @generated SignedSource<<71dc703d45fd8d1773fb05a417d1f915>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type MergedActivitySeverity = "DEBUG" | "ERROR" | "INFO" | "WARN" | "%future added value";
export type MergedActivitySource = "CONNECTOR" | "FORK_WALK" | "HITL" | "PATCHBAY_ADDON" | "SYSTEM_LOG" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type MergedActivityRelay_query$data = {
  readonly mergedActivityConnection: {
    readonly degradedSources: ReadonlyArray<string>;
    readonly edges: ReadonlyArray<{
      readonly cursor: string;
      readonly node: {
        readonly correlationId: string | null | undefined;
        readonly detailCode: string | null | undefined;
        readonly entryId: string;
        readonly fieldsJson: string;
        readonly keeper: string | null | undefined;
        readonly observedAt: number;
        readonly routeHref: string | null | undefined;
        readonly severity: MergedActivitySeverity;
        readonly source: MergedActivitySource;
        readonly title: string;
      };
    }>;
    readonly generatedAt: number;
    readonly pageInfo: {
      readonly endCursor: string | null | undefined;
      readonly hasNextPage: boolean;
    };
    readonly sourceCounts: ReadonlyArray<{
      readonly count: number;
      readonly source: MergedActivitySource;
    }>;
    readonly totalLoaded: number;
  };
  readonly " $fragmentType": "MergedActivityRelay_query";
};
export type MergedActivityRelay_query$key = {
  readonly " $data"?: MergedActivityRelay_query$data;
  readonly " $fragmentSpreads": FragmentRefs<"MergedActivityRelay_query">;
};

import MergedActivityRelayNextQuery_graphql from './MergedActivityRelayNextQuery.graphql';

const node: ReaderFragment = (function(){
var v0 = [
  "mergedActivityConnection"
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "source",
  "storageKey": null
};
return {
  "argumentDefinitions": [
    {
      "defaultValue": null,
      "kind": "LocalArgument",
      "name": "after"
    },
    {
      "defaultValue": null,
      "kind": "LocalArgument",
      "name": "first"
    },
    {
      "defaultValue": null,
      "kind": "LocalArgument",
      "name": "keeper"
    },
    {
      "defaultValue": null,
      "kind": "LocalArgument",
      "name": "search"
    },
    {
      "defaultValue": null,
      "kind": "LocalArgument",
      "name": "sources"
    }
  ],
  "kind": "Fragment",
  "metadata": {
    "connection": [
      {
        "count": "first",
        "cursor": "after",
        "direction": "forward",
        "path": (v0/*:: as any*/)
      }
    ],
    "refetch": {
      "connection": {
        "forward": {
          "count": "first",
          "cursor": "after"
        },
        "backward": null,
        "path": (v0/*:: as any*/)
      },
      "fragmentPathInResult": [],
      "operation": MergedActivityRelayNextQuery_graphql
    }
  },
  "name": "MergedActivityRelay_query",
  "selections": [
    {
      "alias": "mergedActivityConnection",
      "args": [
        {
          "kind": "Variable",
          "name": "keeper",
          "variableName": "keeper"
        },
        {
          "kind": "Variable",
          "name": "search",
          "variableName": "search"
        },
        {
          "kind": "Variable",
          "name": "sources",
          "variableName": "sources"
        }
      ],
      "concreteType": "MergedActivityConnection",
      "kind": "LinkedField",
      "name": "__MergedActivityRelay_mergedActivityConnection_connection",
      "plural": false,
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "generatedAt",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "totalLoaded",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "concreteType": "MergedActivityEdge",
          "kind": "LinkedField",
          "name": "edges",
          "plural": true,
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "cursor",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "concreteType": "MergedActivityEntry",
              "kind": "LinkedField",
              "name": "node",
              "plural": false,
              "selections": [
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "entryId",
                  "storageKey": null
                },
                (v1/*:: as any*/),
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "severity",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "observedAt",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "keeper",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "title",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "detailCode",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "correlationId",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "routeHref",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "fieldsJson",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "__typename",
                  "storageKey": null
                }
              ],
              "storageKey": null
            }
          ],
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "concreteType": "PageInfo",
          "kind": "LinkedField",
          "name": "pageInfo",
          "plural": false,
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "hasNextPage",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "endCursor",
              "storageKey": null
            }
          ],
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "concreteType": "MergedActivitySourceCount",
          "kind": "LinkedField",
          "name": "sourceCounts",
          "plural": true,
          "selections": [
            (v1/*:: as any*/),
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "count",
              "storageKey": null
            }
          ],
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "degradedSources",
          "storageKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "type": "Query",
  "abstractKey": null
};
})();

(node as any).hash = "7963a893bed1ab05b0aabaa1da23dd7c";

export default node;
