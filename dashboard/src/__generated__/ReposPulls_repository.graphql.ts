/**
 * @generated SignedSource<<598fbbbb39118373fc82e42d3572e44e>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type PullCheckState = "FAILING" | "NONE" | "PASSING" | "RUNNING" | "%future added value";
export type PullHeadReview = "NOT_REVIEWED_ON_HEAD" | "REVIEWED_ON_HEAD" | "REVIEW_HISTORY_INCOMPLETE" | "UNKNOWN" | "%future added value";
export type PullMergeable = "CONFLICTING" | "MERGEABLE" | "UNKNOWN" | "%future added value";
export type PullReviewState = "APPROVED" | "CHANGES_REQUESTED" | "NONE" | "WAITING" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type ReposPulls_repository$data = {
  readonly pulls: {
    readonly __typename: "PullsFailed";
    readonly failure: {
      readonly __typename: "PullsForbidden";
      readonly status: number;
    } | {
      readonly __typename: "PullsGraphqlErrors";
      readonly messages: ReadonlyArray<string>;
    } | {
      readonly __typename: "PullsHttpStatus";
      readonly status: number;
    } | {
      readonly __typename: "PullsRateLimited";
      readonly __typename: "PullsRateLimited";
    } | {
      readonly __typename: "PullsRepositoryNotVisible";
      readonly __typename: "PullsRepositoryNotVisible";
    } | {
      readonly __typename: "PullsResponseUnreadable";
      readonly message: string;
    } | {
      readonly __typename: "PullsTokenRejected";
      readonly __typename: "PullsTokenRejected";
    } | {
      readonly __typename: "PullsTransportFailed";
      readonly message: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
    readonly observedAt: number;
  } | {
    readonly __typename: "PullsNotGithub";
    readonly __typename: "PullsNotGithub";
  } | {
    readonly __typename: "PullsNotRead";
    readonly __typename: "PullsNotRead";
  } | {
    readonly __typename: "PullsRead";
    readonly observedAt: number;
    readonly pulls: ReadonlyArray<{
      readonly author: string | null | undefined;
      readonly checks: PullCheckState;
      readonly draft: boolean;
      readonly headApproved: boolean | null | undefined;
      readonly headReview: PullHeadReview;
      readonly keeper: string | null | undefined;
      readonly mergeable: PullMergeable;
      readonly number: number;
      readonly review: PullReviewState;
      readonly title: string | null | undefined;
    }>;
    readonly undecodable: number;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
  readonly slug: string | null | undefined;
  readonly " $fragmentType": "ReposPulls_repository";
};
export type ReposPulls_repository$key = {
  readonly " $data"?: ReposPulls_repository$data;
  readonly " $fragmentSpreads": FragmentRefs<"ReposPulls_repository">;
};

const node: ReaderFragment = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "observedAt",
  "storageKey": null
},
v2 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "status",
    "storageKey": null
  }
],
v3 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "message",
    "storageKey": null
  }
];
return {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "ReposPulls_repository",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "slug",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": null,
      "kind": "LinkedField",
      "name": "pulls",
      "plural": false,
      "selections": [
        (v0/*:: as any*/),
        {
          "kind": "InlineFragment",
          "selections": [
            (v1/*:: as any*/),
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "undecodable",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "concreteType": "PullRequest",
              "kind": "LinkedField",
              "name": "pulls",
              "plural": true,
              "selections": [
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "number",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "draft",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "checks",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "review",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "mergeable",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "headReview",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "headApproved",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "author",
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
                }
              ],
              "storageKey": null
            }
          ],
          "type": "PullsRead",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": [
            (v1/*:: as any*/),
            {
              "alias": null,
              "args": null,
              "concreteType": null,
              "kind": "LinkedField",
              "name": "failure",
              "plural": false,
              "selections": [
                (v0/*:: as any*/),
                {
                  "kind": "InlineFragment",
                  "selections": (v2/*:: as any*/),
                  "type": "PullsForbidden",
                  "abstractKey": null
                },
                {
                  "kind": "InlineFragment",
                  "selections": (v2/*:: as any*/),
                  "type": "PullsHttpStatus",
                  "abstractKey": null
                },
                {
                  "kind": "InlineFragment",
                  "selections": [
                    {
                      "alias": null,
                      "args": null,
                      "kind": "ScalarField",
                      "name": "messages",
                      "storageKey": null
                    }
                  ],
                  "type": "PullsGraphqlErrors",
                  "abstractKey": null
                },
                {
                  "kind": "InlineFragment",
                  "selections": (v3/*:: as any*/),
                  "type": "PullsTransportFailed",
                  "abstractKey": null
                },
                {
                  "kind": "InlineFragment",
                  "selections": (v3/*:: as any*/),
                  "type": "PullsResponseUnreadable",
                  "abstractKey": null
                }
              ],
              "storageKey": null
            }
          ],
          "type": "PullsFailed",
          "abstractKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "type": "Repository",
  "abstractKey": null
};
})();

(node as any).hash = "e0e07e0fdfbdf565eec56b66bfaf75aa";

export default node;
