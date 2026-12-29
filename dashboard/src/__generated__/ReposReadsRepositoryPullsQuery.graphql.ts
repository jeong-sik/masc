/**
 * @generated SignedSource<<bb658a789257f849ce60366a64aa3e1e>>
 * @relayHash 749a6fd6cae35fb9739b4155a7a02ad6
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID ea0a52749d4dbaf86ac756e3dab80f5f3e911381654fd929b1aa0a0f44913c2b

import { ConcreteRequest } from 'relay-runtime';
export type PullCheckState = "FAILING" | "NONE" | "PASSING" | "RUNNING" | "%future added value";
export type PullHeadReview = "NOT_REVIEWED_ON_HEAD" | "REVIEWED_ON_HEAD" | "REVIEW_HISTORY_INCOMPLETE" | "UNKNOWN" | "%future added value";
export type PullMergeable = "CONFLICTING" | "MERGEABLE" | "UNKNOWN" | "%future added value";
export type PullReviewState = "APPROVED" | "CHANGES_REQUESTED" | "NONE" | "WAITING" | "%future added value";
export type PullsTokenFileError = "CONTROL_CHARACTER" | "EMPTY" | "JSON_DOCUMENT" | "MISSING" | "NOT_AN_OWNED_REGULAR_FILE" | "NOT_PRIVATE" | "RELATIVE_PATH" | "%future added value";
export type ReposReadsRepositoryPullsQuery$variables = Record<PropertyKey, never>;
export type ReposReadsRepositoryPullsQuery$data = {
  readonly repositoryPulls: {
    readonly keepers: {
      readonly __typename: "PullsKeepersListFailed";
      readonly reason: string;
    } | {
      readonly __typename: "PullsKeepersListed";
      readonly listed: boolean;
    } | {
      readonly __typename: "PullsKeepersNotListed";
      readonly notListed: boolean;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
    readonly reader: {
      readonly __typename: "PullsReaderDeclarationInvalid";
      readonly reason: string;
    } | {
      readonly __typename: "PullsReaderNotDeclared";
      readonly notDeclared: boolean;
    } | {
      readonly __typename: "PullsReaderReady";
      readonly ready: boolean;
    } | {
      readonly __typename: "PullsReaderTokenUnreadable";
      readonly error: PullsTokenFileError;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    };
    readonly repositories: ReadonlyArray<{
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
          readonly resetAt: number | null | undefined;
        } | {
          readonly __typename: "PullsRepositoryNotVisible";
          readonly notVisible: boolean;
        } | {
          readonly __typename: "PullsResponseUnreadable";
          readonly message: string;
        } | {
          readonly __typename: "PullsTokenRejected";
          readonly rejected: boolean;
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
        readonly notGithub: boolean;
      } | {
        readonly __typename: "PullsNotRead";
        readonly notRead: boolean;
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
      readonly repositoryId: string;
      readonly slug: string | null | undefined;
    }>;
    readonly repositoriesError: string | null | undefined;
  };
};
export type ReposReadsRepositoryPullsQuery = {
  response: ReposReadsRepositoryPullsQuery$data;
  variables: ReposReadsRepositoryPullsQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v1 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "reason",
    "storageKey": null
  }
],
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "observedAt",
  "storageKey": null
},
v3 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "status",
    "storageKey": null
  }
],
v4 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "message",
    "storageKey": null
  }
],
v5 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "RepositoryPulls",
    "kind": "LinkedField",
    "name": "repositoryPulls",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "reader",
        "plural": false,
        "selections": [
          (v0/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "notDeclared",
                "storageKey": null
              }
            ],
            "type": "PullsReaderNotDeclared",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v1/*:: as any*/),
            "type": "PullsReaderDeclarationInvalid",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "error",
                "storageKey": null
              }
            ],
            "type": "PullsReaderTokenUnreadable",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "ready",
                "storageKey": null
              }
            ],
            "type": "PullsReaderReady",
            "abstractKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "keepers",
        "plural": false,
        "selections": [
          (v0/*:: as any*/),
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "notListed",
                "storageKey": null
              }
            ],
            "type": "PullsKeepersNotListed",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "listed",
                "storageKey": null
              }
            ],
            "type": "PullsKeepersListed",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": (v1/*:: as any*/),
            "type": "PullsKeepersListFailed",
            "abstractKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "repositoriesError",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "RepositoryPullsEntry",
        "kind": "LinkedField",
        "name": "repositories",
        "plural": true,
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
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "notRead",
                    "storageKey": null
                  }
                ],
                "type": "PullsNotRead",
                "abstractKey": null
              },
              {
                "kind": "InlineFragment",
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "notGithub",
                    "storageKey": null
                  }
                ],
                "type": "PullsNotGithub",
                "abstractKey": null
              },
              {
                "kind": "InlineFragment",
                "selections": [
                  (v2/*:: as any*/),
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
                  (v2/*:: as any*/),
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
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "notVisible",
                            "storageKey": null
                          }
                        ],
                        "type": "PullsRepositoryNotVisible",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "rejected",
                            "storageKey": null
                          }
                        ],
                        "type": "PullsTokenRejected",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": [
                          {
                            "alias": null,
                            "args": null,
                            "kind": "ScalarField",
                            "name": "resetAt",
                            "storageKey": null
                          }
                        ],
                        "type": "PullsRateLimited",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": (v3/*:: as any*/),
                        "type": "PullsForbidden",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": (v3/*:: as any*/),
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
                        "selections": (v4/*:: as any*/),
                        "type": "PullsTransportFailed",
                        "abstractKey": null
                      },
                      {
                        "kind": "InlineFragment",
                        "selections": (v4/*:: as any*/),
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
        "storageKey": null
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "ReposReadsRepositoryPullsQuery",
    "selections": (v5/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "ReposReadsRepositoryPullsQuery",
    "selections": (v5/*:: as any*/)
  },
  "params": {
    "cacheID": "749a6fd6cae35fb9739b4155a7a02ad6",
    "id": "ea0a52749d4dbaf86ac756e3dab80f5f3e911381654fd929b1aa0a0f44913c2b",
    "metadata": {},
    "name": "ReposReadsRepositoryPullsQuery",
    "operationKind": "query",
    "text": "query ReposReadsRepositoryPullsQuery {\n  repositoryPulls {\n    reader {\n      __typename\n      ... on PullsReaderNotDeclared {\n        notDeclared\n      }\n      ... on PullsReaderDeclarationInvalid {\n        reason\n      }\n      ... on PullsReaderTokenUnreadable {\n        error\n      }\n      ... on PullsReaderReady {\n        ready\n      }\n    }\n    keepers {\n      __typename\n      ... on PullsKeepersNotListed {\n        notListed\n      }\n      ... on PullsKeepersListed {\n        listed\n      }\n      ... on PullsKeepersListFailed {\n        reason\n      }\n    }\n    repositoriesError\n    repositories {\n      repositoryId\n      slug\n      pulls {\n        __typename\n        ... on PullsNotRead {\n          notRead\n        }\n        ... on PullsNotGithub {\n          notGithub\n        }\n        ... on PullsRead {\n          observedAt\n          undecodable\n          pulls {\n            number\n            draft\n            checks\n            review\n            mergeable\n            headReview\n            headApproved\n            author\n            keeper\n            title\n          }\n        }\n        ... on PullsFailed {\n          observedAt\n          failure {\n            __typename\n            ... on PullsRepositoryNotVisible {\n              notVisible\n            }\n            ... on PullsTokenRejected {\n              rejected\n            }\n            ... on PullsRateLimited {\n              resetAt\n            }\n            ... on PullsForbidden {\n              status\n            }\n            ... on PullsHttpStatus {\n              status\n            }\n            ... on PullsGraphqlErrors {\n              messages\n            }\n            ... on PullsTransportFailed {\n              message\n            }\n            ... on PullsResponseUnreadable {\n              message\n            }\n          }\n        }\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "f701764abc3ad17027f95245e54e9c17";

export default node;
