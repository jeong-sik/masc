/**
 * @generated SignedSource<<312d3f68f9ec8924611ae85b3fce7138>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type TaskHistorySource = "ACTIVITY" | "AUDIT" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type TaskHistorySectionList_task$data = {
  readonly history: {
    readonly edges: ReadonlyArray<{
      readonly node: {
        readonly eventJson: string;
        readonly file: string;
        readonly offset: number;
        readonly source: TaskHistorySource;
      };
    }>;
    readonly pageInfo: {
      readonly endCursor: string | null | undefined;
      readonly hasNextPage: boolean;
    };
    readonly problem: {
      readonly __typename: "TaskHistoryInvalidEvent";
      readonly file: string;
      readonly offset: number;
    } | {
      readonly __typename: "TaskHistoryInvalidLayout";
      readonly entry: string;
    } | {
      readonly __typename: "TaskHistorySourceChanged";
      readonly __typename: "TaskHistorySourceChanged";
    } | {
      readonly __typename: "TaskHistoryUnavailable";
      readonly __typename: "TaskHistoryUnavailable";
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    } | null | undefined;
  };
  readonly id: string;
  readonly " $fragmentType": "TaskHistorySectionList_task";
};
export type TaskHistorySectionList_task$key = {
  readonly " $data"?: TaskHistorySectionList_task$data;
  readonly " $fragmentSpreads": FragmentRefs<"TaskHistorySectionList_task">;
};

const node: ReaderFragment = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "file",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "offset",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
};
return {
  "argumentDefinitions": [
    {
      "defaultValue": 20,
      "kind": "LocalArgument",
      "name": "count"
    },
    {
      "defaultValue": null,
      "kind": "LocalArgument",
      "name": "cursor"
    }
  ],
  "kind": "Fragment",
  "metadata": {
    "connection": [
      {
        "count": "count",
        "cursor": "cursor",
        "direction": "forward",
        "path": [
          "history"
        ]
      }
    ]
  },
  "name": "TaskHistorySectionList_task",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "id",
      "storageKey": null
    },
    {
      "alias": "history",
      "args": null,
      "concreteType": "TaskHistoryConnection",
      "kind": "LinkedField",
      "name": "__TaskHistorySectionList_history_connection",
      "plural": false,
      "selections": [
        {
          "alias": null,
          "args": null,
          "concreteType": "TaskHistoryEdge",
          "kind": "LinkedField",
          "name": "edges",
          "plural": true,
          "selections": [
            {
              "alias": null,
              "args": null,
              "concreteType": "TaskHistoryEvent",
              "kind": "LinkedField",
              "name": "node",
              "plural": false,
              "selections": [
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "source",
                  "storageKey": null
                },
                (v0/*:: as any*/),
                (v1/*:: as any*/),
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "eventJson",
                  "storageKey": null
                },
                (v2/*:: as any*/)
              ],
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "cursor",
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
              "name": "endCursor",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "hasNextPage",
              "storageKey": null
            }
          ],
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "concreteType": null,
          "kind": "LinkedField",
          "name": "problem",
          "plural": false,
          "selections": [
            (v2/*:: as any*/),
            {
              "kind": "InlineFragment",
              "selections": [
                (v0/*:: as any*/),
                (v1/*:: as any*/)
              ],
              "type": "TaskHistoryInvalidEvent",
              "abstractKey": null
            },
            {
              "kind": "InlineFragment",
              "selections": [
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "entry",
                  "storageKey": null
                }
              ],
              "type": "TaskHistoryInvalidLayout",
              "abstractKey": null
            }
          ],
          "storageKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "type": "Task",
  "abstractKey": null
};
})();

(node as any).hash = "4ff538905d0e04e0ab37199c17ba4638";

export default node;
