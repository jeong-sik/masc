/**
 * @generated SignedSource<<5b0a0ae996d5995ea2a2097e348766dd>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type BoardHearths_query$data = {
  readonly boardHearths: ReadonlyArray<{
    readonly count: number;
    readonly name: string;
  }>;
  readonly boardSubBoards: {
    readonly __typename: "BoardSubBoardsReady";
    readonly subBoards: ReadonlyArray<{
      readonly description: string;
      readonly name: string;
      readonly postCount: number;
      readonly slug: string;
    }>;
  } | {
    readonly __typename: "BoardSubBoardsUnavailable";
    readonly detail: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
  readonly " $fragmentType": "BoardHearths_query";
};
export type BoardHearths_query$key = {
  readonly " $data"?: BoardHearths_query$data;
  readonly " $fragmentSpreads": FragmentRefs<"BoardHearths_query">;
};

const node: ReaderFragment = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "name",
  "storageKey": null
};
return {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "BoardHearths_query",
  "selections": [
    {
      "alias": null,
      "args": null,
      "concreteType": "BoardHearth",
      "kind": "LinkedField",
      "name": "boardHearths",
      "plural": true,
      "selections": [
        (v0/*:: as any*/),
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
      "concreteType": null,
      "kind": "LinkedField",
      "name": "boardSubBoards",
      "plural": false,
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
            {
              "alias": null,
              "args": null,
              "concreteType": "BoardSubBoard",
              "kind": "LinkedField",
              "name": "subBoards",
              "plural": true,
              "selections": [
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "slug",
                  "storageKey": null
                },
                (v0/*:: as any*/),
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "description",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "postCount",
                  "storageKey": null
                }
              ],
              "storageKey": null
            }
          ],
          "type": "BoardSubBoardsReady",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "detail",
              "storageKey": null
            }
          ],
          "type": "BoardSubBoardsUnavailable",
          "abstractKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "type": "Query",
  "abstractKey": null
};
})();

(node as any).hash = "ea33197b72106e670dd91a6d53db2dbd";

export default node;
