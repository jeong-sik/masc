/**
 * @generated SignedSource<<98715952396c91de29ce65a360c970e9>>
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
export type RepositoryStatus = "ACTIVE" | "CLONING" | "ERROR" | "PAUSED" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type ReposList_repositories$data = ReadonlyArray<{
  readonly autoSync: boolean;
  readonly name: string;
  readonly pulls: {
    readonly __typename: "PullsNotGithub";
    readonly __typename: "PullsNotGithub";
  } | {
    readonly __typename: "PullsNotRead";
    readonly __typename: "PullsNotRead";
  } | {
    readonly __typename: "PullsRead";
    readonly pulls: ReadonlyArray<{
      readonly checks: PullCheckState;
      readonly draft: boolean;
      readonly headApproved: boolean | null | undefined;
      readonly headReview: PullHeadReview;
      readonly mergeable: PullMergeable;
      readonly review: PullReviewState;
    }>;
    readonly undecodable: number;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
  readonly repositoryId: string;
  readonly status: RepositoryStatus;
  readonly updatedAt: number | null | undefined;
  readonly " $fragmentType": "ReposList_repositories";
}>;
export type ReposList_repositories$key = ReadonlyArray<{
  readonly " $data"?: ReposList_repositories$data;
  readonly " $fragmentSpreads": FragmentRefs<"ReposList_repositories">;
}>;

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": {
    "plural": true
  },
  "name": "ReposList_repositories",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "repositoryId",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "name",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "status",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "autoSync",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "updatedAt",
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
                }
              ],
              "storageKey": null
            }
          ],
          "type": "PullsRead",
          "abstractKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "type": "Repository",
  "abstractKey": null
};

(node as any).hash = "5b18865f9f38f7618ecd6e70086e434e";

export default node;
